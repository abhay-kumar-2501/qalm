# Decision memo: on-device agent (round 2)

2026-12-03. Details: `docs/ONDEVICE-AGENT-PRD.md`, starting with its "Round 2" section, which takes precedence over the rest of that document.

## The decision

Ship **"reliable tasks, taught once"**, not "a small local agent that tries anything."

1. **Reliability first, on the Mac.** Code runs the steps: recipes, App Intents and system frameworks. A local model only classifies, extracts and fills slots. Every write is previewed, has a receipt and can be undone. For hero jobs nothing leaves the Mac, and the receipt says so.
2. **Local model: Qwen3.5-4B with the qalm recipe** (replaces Granite). It runs on llama.cpp in the sandboxed, no-network XPC service. Apple's model stays the zero-download tier for classify and read.
3. **Teach once, run here.** For a task no recipe covers, Claude works out the steps once, per task and with consent, using handles and never file contents. qalm then saves the result as a recipe that replays offline. This "cloud plans once, Mac replays" pattern is the best-fit hybrid among frontier agents (Simular, Microsoft).
4. **Not doing:** local multi-step planning in free form, local UI-tree acting on arbitrary apps, or on-Mac fine-tuning.

## Why

1. **The recipe lifts a 4B model to 88% on held-out tasks.** On 110 new tasks, task success went from 30/43 to 38/43 on the test split and from 61/67 to 65/67 on dev. The gains came from a code shortlist (+6), better descriptions and few-shot examples (+5), code-resolved dates and paths (+3), and explicit rules (+1). Calls were 100% valid; ask 5/5, decline 3/3, dates 8/8, injection resisted 3/4.
2. **A bigger or tuned model doesn't beat it.** Qwen3.5-9B with the recipe scores the same as the 4B (65/67) at twice the latency. A LoRA adapter trained on this Mac didn't help; only one layer fits in 16 GB. Granite over-asks (31/43 at best).
3. **The frontier is cloud-based, slow and costly.** The best agents complete about half of hour-long tasks at $8–28 each. Nothing that fits in 16 GB comes close on open-ended computer use. On the Mac the field is open: the best published Mac-native score is 37%, and agents scored 0% on file management.
4. **Siri covers simple single steps for free.** Per research, Siri in the next macOS does single steps but can't move or rename files and has no undo. qalm wins on file and document jobs, verified results, undo and never stealing focus.
5. **The engineering already passed its spikes.** OD0 confirmed that Metal runs inside a no-network sandboxed XPC service, with a 281 MB service footprint plus the model.

## Numbers (110-task suite, lenient task success)

| Model | Native dev / test | With recipe dev / test |
|---|---|---|
| Qwen3.5-4B | 61/67, 30/43 | **65/67, 38/43 (88%)** |
| Granite 4.1 3B | 42/67, 25/43 | 49/67, 31/43 |
| Qwen3.5-9B | 57/67 | 65/67 |
| Qwen 4B + LoRA (one layer) | 48/67, 28/43 | not run |

Speed was measured with CI running throughout: 4.9 s per step with the recipe. On a quiet Mac the earlier round measured 28 tok/s decode. In Low Power Mode on battery, decode drops to 7–10 tok/s.

## Risks and limits

- **Multi-step is still the weak spot:** 5/8 on test. Multi-step jobs ship as recipes or as "teach once", not as free local planning.
- **The evidence is thin:** 110 tasks, one machine, and a fixture written by the same team. Launch needs a 100-task hero suite, 3 trials, and 8 GB Macs too.
- **Prompt cache:** llama.cpp's default 8 GB prompt cache must stay off. The embedded build (#86) clears state and gates memory growth at under 50 MB per 30 generations.
- **Apple's adapters are closed.** Training needs 32 GB, and adapter support ends with the next OS.

## Owner decisions

Accepted 2026-12-03 and still standing: no LFM3; XPC from day one; external runtimes for development only; a 4 GB loaded-model budget (0 when idle); the reader on Apple's model; the local tier as the keyless first run. The build waits until after P2.

Round 2 changes the default model to Qwen3.5-4B and adds "teach once." The manager picked these under the owner's standing "pick the recommended option" rule; the owner can reverse them.

Open for the owner:

1. **Teach once.** Use Claude per task with consent. Recommended yes, with a per-kind "always allow" toggle that is off by default.
2. **Rename "Autopilot".** Recommended: the UI says "tasks", with Preview, Receipt, Undo, "On this Mac" and "Learned".
3. **Agent-trained 4B models.** Testing Fara1.5-4B and GUI-Owl-1.5-4B for UI grounding needs new downloads, so it waits for the owner's yes.
4. **Cloud fine-tune.** Run one later on a rented GPU with 5–15K verified examples, shipped only if it beats the recipe.
