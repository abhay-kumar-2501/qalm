import Darwin
import Foundation
import QalmInferenceProtocol
import QalmInferenceService
import llama

/// llama.cpp (pinned b12939) behind `InferenceEngine`. Model-agnostic: any GGUF that llama.cpp
/// loads. Weights are memory-mapped from the descriptor the host passed and all layers go to Metal
/// by default. Nothing is written to disk: no KV, prompt or session cache is ever saved, and the
/// KV memory is cleared before and after every generation, so no two requests share context.
/// Used only on `InferenceServiceHandler`'s work thread.
final class LlamaEngine: InferenceEngine {
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var file: UnsafeMutablePointer<FILE>?
    private(set) var contextLength = 0

    var isLoaded: Bool { model != nil && context != nil }

    deinit { freeModel() }

    func load(fileDescriptor fd: Int32, params: InferenceLoadParams) throws(InferenceError) -> InferenceModelInfo {
        freeModel()
        let start = DispatchTime.now().uptimeNanoseconds
        // Own a duplicate so the model outlives the XPC message's FileHandle.
        let owned = dup(fd)
        guard owned >= 0 else { throw .badModelHandle("could not duplicate the handle") }
        guard let stream = fdopen(owned, "rb") else {
            close(owned)
            throw .badModelHandle("could not read the handle")
        }
        // llama reads the GGUF from the stream's current position, and a dup shares the offset.
        guard fseeko(stream, 0, SEEK_SET) == 0 else {
            fclose(stream)
            throw .badModelHandle("could not seek the handle")
        }

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = params.gpuLayers.map { Int32($0) } ?? -1   // negative: every layer
        modelParams.load_mode = LLAMA_LOAD_MODE_MMAP                         // b12939: replaces use_mmap
        // CPU repack buffers copy the weights into anonymous memory (about 2x RSS on the CPU path,
        // OD0 gotcha G6). Keep the weights mapped from the file instead.
        modelParams.use_extra_bufts = false
        guard let loaded = llama_model_load_from_file_ptr(stream, modelParams) else {
            fclose(stream)
            throw .modelLoadFailed
        }

        var contextParams = llama_context_default_params()
        contextParams.n_ctx = UInt32(params.contextLength)
        contextParams.n_batch = UInt32(min(512, params.contextLength))
        contextParams.n_ubatch = contextParams.n_batch
        contextParams.n_seq_max = 1
        contextParams.no_perf = true
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads
        guard let ctx = llama_init_from_model(loaded, contextParams) else {
            llama_model_free(loaded)
            fclose(stream)
            throw .modelLoadFailed
        }

        model = loaded
        context = ctx
        file = stream
        contextLength = Int(llama_n_ctx(ctx))
        let vocab = llama_model_get_vocab(loaded)
        return InferenceModelInfo(
            contextLength: contextLength,
            trainedContextLength: Int(llama_model_n_ctx_train(loaded)),
            vocabularySize: Int(llama_vocab_n_tokens(vocab)),
            loadSeconds: Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
    }

    func tokenize(_ text: String) throws(InferenceError) -> [Int32] {
        guard let model else { throw .modelNotLoaded }
        let vocab = llama_model_get_vocab(model)
        let bytes = Int32(clamping: text.utf8.count)
        // At most one token per byte, plus the special tokens the model adds.
        var capacity = bytes + 8
        for _ in 0..<2 {
            var tokens = [llama_token](repeating: 0, count: Int(capacity))
            // parse_special: true, so the host's chat template tokens are recognised. The host strips
            // special-token text from untrusted content before it builds the prompt.
            let n = llama_tokenize(vocab, text, bytes, &tokens, capacity, true, true)
            if n >= 0 { return Array(tokens.prefix(Int(n))) }
            if n == Int32.min { break }
            capacity = -n
        }
        throw .tokenizeFailed
    }

    func generate(promptTokens: [Int32], request: InferenceGenerateRequest,
                  cancel: InferenceCancelFlag) throws(InferenceError) -> InferenceGenerateResult {
        guard let model, let context else { throw .modelNotLoaded }
        let vocab = llama_model_get_vocab(model)
        let memory = llama_get_memory(context)
        llama_memory_clear(memory, true)
        // Stops a long prefill or decode inside llama_process where the backend supports it; the
        // loops below also check the flag between batches and tokens.
        llama_set_abort_callback(context, { data in
            guard let data else { return false }
            return Unmanaged<InferenceCancelFlag>.fromOpaque(data).takeUnretainedValue().isCancelled
        }, Unmanaged.passUnretained(cancel).toOpaque())
        defer {
            llama_set_abort_callback(context, nil, nil)
            llama_memory_clear(memory, true)
        }

        let sampler = try makeSampler(vocab: vocab, request: request)
        defer { llama_sampler_free(sampler) }
        guard let batch = llama_batch_ext_init(context) else { throw .generationFailed(code: -100) }
        defer { llama_batch_ext_free(batch) }

        let clockStart = DispatchTime.now().uptimeNanoseconds
        var position: Int32 = 0
        func elapsed(since t: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t) / 1e9 }
        func result(_ bytes: [UInt8], _ reason: InferenceStopReason, _ generated: Int,
                    prompt: Double, generation: Double) -> InferenceGenerateResult {
            // A stop, maxTokens or cancel can cut a multi-byte character; drop the partial bytes.
            InferenceGenerateResult(text: String(decoding: InferenceUTF8.trimIncompleteTail(bytes), as: UTF8.self),
                                    stopReason: reason,
                                    promptTokens: promptTokens.count, generatedTokens: generated,
                                    promptSeconds: prompt, generationSeconds: generation)
        }

        // Prefill.
        let prefilled = try process(promptTokens[...], batch: batch, context: context, position: &position, cancel: cancel)
        if !prefilled {
            return result([], .cancelled, 0, prompt: elapsed(since: clockStart), generation: 0)
        }
        let promptSeconds = elapsed(since: clockStart)

        // Decode.
        let genStart = DispatchTime.now().uptimeNanoseconds
        let stops = request.stop.map { Array($0.utf8) }
        let longestStop = stops.map(\.count).max() ?? 0
        var output: [UInt8] = []
        var generated = 0
        var reason = InferenceStopReason.maxTokens
        var piece = [CChar](repeating: 0, count: 256)
        while generated < request.maxTokens {
            if cancel.isCancelled { reason = .cancelled; break }
            let token = llama_sampler_sample(sampler, context, -1)
            if token < 0 { throw .generationFailed(code: -101) }
            if llama_vocab_is_eog(vocab, token) { reason = .endOfText; break }
            generated += 1

            var n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if n < 0 {
                piece = [CChar](repeating: 0, count: Int(-n))
                n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            }
            let before = output.count
            if n > 0 { output.append(contentsOf: piece[0..<Int(n)].map { UInt8(bitPattern: $0) }) }
            if let cut = InferenceStopMatcher.firstStop(in: output, from: max(0, before - max(0, longestStop - 1)), stops: stops) {
                output.removeSubrange(cut...)
                reason = .stopSequence
                break
            }
            if generated == request.maxTokens { break }
            if Int(position) >= contextLength { reason = .contextFull; break }
            let decoded = try process([token][...], batch: batch, context: context, position: &position, cancel: cancel)
            if !decoded {
                reason = .cancelled
                break
            }
        }
        return result(output, reason, generated, prompt: promptSeconds, generation: elapsed(since: genStart))
    }

    func unload() { freeModel() }

    // MARK: Private

    /// Feeds tokens through `llama_process` (the batch-ext API; llama_decode and llama_batch_get_one
    /// are deprecated in b12939). Logits are requested for the last token only. Returns false when
    /// cancelled.
    private func process(_ tokens: ArraySlice<Int32>, batch: OpaquePointer, context: OpaquePointer,
                         position: inout Int32, cancel: InferenceCancelFlag) throws(InferenceError) -> Bool {
        var next = tokens.startIndex
        while next < tokens.endIndex {
            if cancel.isCancelled { return false }
            llama_batch_ext_clear(batch)
            var added = 0
            while next < tokens.endIndex {
                let idx = llama_batch_ext_add_token(batch, 0, tokens[next])
                if idx == -1 && added > 0 { break }                     // batch full: process this one
                guard idx >= 0 else { throw .generationFailed(code: Int(idx)) }
                var pos = position
                guard llama_batch_ext_set_pos(batch, idx, &pos),
                      llama_batch_ext_set_output_logits(batch, idx, next == tokens.endIndex - 1) else {
                    throw .generationFailed(code: -102)
                }
                position += 1
                added += 1
                next += 1
            }
            let rc = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if rc == 2 { return false }                                 // aborted by the cancel flag
            guard rc == 0 else { throw .generationFailed(code: Int(rc)) }
        }
        return true
    }

    private func makeSampler(vocab: OpaquePointer?, request: InferenceGenerateRequest) throws(InferenceError) -> UnsafeMutablePointer<llama_sampler> {
        var chainParams = llama_sampler_chain_default_params()
        chainParams.no_perf = true
        guard let chain = llama_sampler_chain_init(chainParams) else { throw .generationFailed(code: -103) }
        if let grammar = request.grammar {
            // GBNF with start symbol `root`. NULL means the grammar did not parse.
            guard let constrained = llama_sampler_init_grammar(vocab, grammar, "root") else {
                llama_sampler_free(chain)
                throw .invalidGrammar
            }
            llama_sampler_chain_add(chain, constrained)
        }
        if request.temperature == 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.95, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(request.temperature)))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(request.seed ?? UInt32.max))   // UInt32.max: random seed
        }
        return chain
    }

    private func freeModel() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        if let file { fclose(file) }
        context = nil
        model = nil
        file = nil
        contextLength = 0
    }
}
