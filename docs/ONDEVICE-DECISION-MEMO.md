# Decision memo: on-device agent

2026-12-03. Details: `docs/ONDEVICE-AGENT-PRD.md`.

## The decision

A local, keyless tier for qalm's background agent, in three layers:

1. **Deterministic first**: recipes, a catalogue of everyday intents, and macOS frameworks; zero or one model call.
2. **Apple's on-device model as free tier 0**: intent choice, slot filling, short reads, an independent verifier. Never the planner, never unattended.
3. **One downloadable open model as the local actor**, on **llama.cpp embedded in qalm** in a **sandboxed XPC service with no network access**. Default Granite 4.1 3B (Apache-2.0, 2.10 GB), chosen by the rule below.

Not MLX for now: it needs the Metal compiler, absent without Xcode. The cloud (the user's key) stays per task, with consent, never an automatic fallback.

## Five reasons

1. **Small models are poor agents and good narrow functions.** Apple's model picked from a five-tool enum 9/10 times but failed as a general tool caller.
2. **The v3 engine already holds the scaffolding** (plan as data, post-conditions, verifier, stall detector, recipes). This is a provider seam and a router, not a rewrite.
3. **llama.cpp is the only serious runtime that builds in this toolchain**, with grammar-constrained decoding and embeddings.
4. **Privacy is checkable**: inference cannot open a socket.
5. **Mass-market fit**: offline, one download.

## The numbers

20 tasks, one trial, strict grader. Native / constrained.

| | Apple model | Qwen3.5-4B | Granite 4.1 3B |
|---|---|---|---|
| Valid calls | n/a | 17 / 19 | 20 / 18 |
| Right tool | 10 / 15 | 17 / 18 | 18 / 18 |
| Right args | 6 / 10 | 17 / 12 | 16 / 14 |
| Refuse or clarify (of 3) | 0 / 1 | 0 / 3 | 3 / 3 |
| Decode, AC | ~33 tok/s | 28 tok/s | 32 tok/s |
| Memory loaded | ~0 (OS) | 3.5 GB | 2.6 GB |

Qwen in Low Power Mode: 7–10 tok/s (a floor). LFM3 was weakest. No model completed both multi-step tasks.

**Decision rule.** Qwen is the default if, constrained: validity 20/20, tool ≥ 18/20, args ≥ 16/20, refuse/clarify ≥ 2/3, warm step ≤ 3 s, memory ≤ 4 GB. Else Granite on the same bar; else LFM3 if licensed. Native mode may ship if native validity is 20/20. Failing all, a 15/20 model ships for single steps only.

**Outcome.** Qwen fails (validity 19/20, args 12/20). Granite fails constrained but passes every number natively, so the rule picks **Granite 4.1 3B, native mode**: a bare pass, for single steps with a confirm line before writes and no local planning. Constrained failures were runaway free-text arguments; retest.

## Risks

- Hard, multi-step and long-text tasks still need the cloud; Apple's model changes with OS updates.
- 2.6 GB loaded exceeds the v3 PRD's 1.5 GB ceiling; budget 4 GB.
- Low Power Mode is slow; local tasks there run in the background only.
- Build spikes pending (xcframework, XPC, Metal in sandbox); fallback: bundled sandboxed `llama-server`.
- Small models obey injected text; evidence is thin (20 tasks, one trial).

## Owner decisions, 2026-12-03: accepted

The owner accepted all six recommendations:


1. LFM3's licence (free only under US$10M revenue) as a default: no LFM3 as a default.
2. Sandboxed XPC inference from the first weights phase: yes, from day one.
3. External runtimes (Ollama, LM Studio): development only: yes.
4. A 4 GB budget for a loaded model, 0 idle: yes.
5. Reader on Apple's model, embedded fallback: yes.
6. Local tier as the keyless first-run path: yes.

The build waits until after P2.
