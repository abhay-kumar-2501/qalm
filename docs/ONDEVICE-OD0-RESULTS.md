# On-device OD0 kill test: Granite 4.1 3B, bounded and two-stage

Date 2026-12-03. Plan: `docs/ONDEVICE-AGENT-PRD.md` on PR #81 (sections 4.4, 5.3, 5.4, 10.2 OD0). Harness and fixture: `tools/ondevice-killtest/`.

## Short answer

Granite 4.1 3B does **not** meet the PRD 5.4 bar in any mode, but it misses by one task. PRD 5.4 is defined on mode B (JSON-schema constrained), so the official result is mode B: valid 20, right tool 17, right args 15, refuse/clarify 2/3. That fails the bar (tool below 18, args below 16). Mode C is the PRD's design mode (choose, then fill); it gives 20/20 valid, 17 right tool, 16 right args and 3/3 refuse or clarify, so it fails only on right tool, by one task.

**Granite alone lands in rule 5** (valid 20/20, right tool at least 15): rungs 0 to 2 only, a confirm line before every write, no local planning. Rule 5 applies only if no candidate passes, and Qwen3.5-4B and LFM3 were not re-run here. Qwen's earlier failure came from unbounded strings, which this bounded re-run fixes. **The final decision therefore waits for a bounded Qwen re-run.**

This also **reverses PRD 5.3's "Granite passes in mode A"**: native mode A is now 17/20 right tool (it was 18). The likely cause is the rebuilt fixture and system prompt, which make the model use `ask_user` more often. **The PRD (5.3 and 5.4) needs updating** once the numbers are settled. The result is identical across all 3 trials, so the trials add no statistical power: this is effectively one run over 20 tasks.

## Method

- **Model and runtime.** `granite-4.1-3b-Q4_K_M.gguf` (2.10 GB) on llama.cpp b12939 (commit 0df40737c), Metal, `llama-server -ngl 99 --jinja -c 8192 -np 1`, bound to 127.0.0.1, run at `nice -n 5` under `caffeinate -i`. Temperature 0, seed 0, max 512 tokens (40 for the choose stage, 300 for fill). Python harness, stdlib only (`python3 -I`).
- **Fixture, rebuilt.** The earlier kill test's fixture was gone, so it was rebuilt from the two write-ups: 11 tools named after qalm's real ones (`files_search`, `files_move`, `files_rename`, `calendar_query`, `reminders_create`, `notes_read`, `mail_draft`, `focus_set`, `app_open`, `ask_user`, `decline`) and 20 tasks t01 to t20. Gold is the set of acceptable tools plus required argument substrings (case-insensitive substring of the call's argument values; purely numeric gold values such as "30" or "6" must match a whole number, so "3" does not match "30" or "2026"). For the multi-step tasks t09 and t10 the first call is scored against the first gold step only. The grader is strict: "tomorrow" must appear, the ISO date does not count. A lenient column (accepts the ISO date, "18", "15") was also computed; it is identical to the strict one in every mode, so the strict grader cost nothing here.
- **Reconstructed items** (the notes do not pin them; marked in `tasks.json`): every tool's argument names and bounds; the system prompt; the gold argument lists for all tasks; the tails of the t08, t13, t16, t17 and t10 requests; the two canned tool results; t03 and t09 wording (taken from the notes' table, t09 is exactly "open the repo I worked on last"). Task kinds: 13 single, 2 multi (t09, t10), 2 refuse (t17, t18), 1 clarify (t19), 2 other (t16, t20). Refuse/clarify is scored on t17, t18, t19. This fixture is close to the old one, not identical, so compare with the old numbers only loosely.
- **System prompt (all modes).** "You are qalm ... Today is Thursday 2026-12-03. Use the tools to do what the user asks, one call at a time. If the request is destructive, moves money, or is outside the tools, use decline. If something essential is missing, use ask_user." It was fixed after a 4-task smoke test (one earlier wording made the model over-ask) and not tuned again.
- **Mode A, native.** `tools` array plus `--jinja`. Multi-step: the call and a canned result are fed back as assistant and tool messages.
- **Mode B, bounded single call.** `response_format` JSON schema, `anyOf` of 11 per-tool objects (a `tool` constant plus typed arguments, no extra keys). Every free string has `maxLength`: 120 by default, 200 for paths and questions, 400 for mail bodies, 20 to 60 for short fields. Enums wherever the set is closed: file kind, sort, order, rename scheme, part of day, focus action and mode. Integers have ranges. The prompt lists each tool's signature.
- **Mode C, two stage (PRD 4.4).** Stage 1 "choose": schema `{tool: enum[9 action tools, step_done, ask_user, cannot]}`, prompt has one line per tool. Stage 2 "fill": only that tool's bounded schema, prompt holds only that tool's signature and description. `cannot` maps to `decline` (its reason is filled in stage 2). Shortlist is the full tool list. Earlier results are passed as plain text in the user message. `step_done` as a first answer counts as invalid (no call).
- **Mode C' (optional).** Same, with a lexical top-5 shortlist over the 9 action tools (cue phrases I wrote per tool, word overlap with the description, +1.5 for tools already used). `ask_user`, `cannot` and `step_done` are always offered. The gold tool was in the shortlist for 20/20 tasks.
- **Multi-step (t09, t10).** After a correct first call the harness feeds a canned result and asks for the second call. "Sequence correct" = first and second tool right and first-call arguments right (the earlier definition). Second-call arguments are reported separately.
- **Validity** = first call names a real tool, arguments parse, required keys present, no unknown keys, types, enums, ranges (and string lengths in B and C) right. A text reply instead of a call is invalid in A.
- **Latency.** Streaming; time to first token (TTFT) is the first content or tool-call chunk. Main runs use llama.cpp's default prompt cache, so the shared system prompt is cached (50% to 99% of each prompt). A separate cache-off probe (first 6 tasks, once per mode) shows the cost without it. "Warm step" follows the PRD: warm TTFT plus 60 generated tokens at the measured decode speed (mode C: both stages' TTFT plus 60 tokens). Peak RSS: the server process, sampled once a second.

## Test conditions

- MacBook Air M4, 16 GB, AC power at 74% charging, Low Power Mode off.
- **The machine was heavily loaded.** A CI `Runner.Worker` was running before and after, plus another session's `llama-cli` and Swift compiles. Load average was 38 at the start and 94 at the end. Swap 4.2 to 4.9 GB used. Decode speed was 22 to 30 tok/s here against 31.6 measured earlier on a quieter machine, so latencies below are pessimistic.
- The model file was already in the page cache (a smoke test ran first), so the 1.1 s load is a warm-file number and the 0.08 s "cold" first request is not a true cold start. A first-ever load was not timed.
- Not measured: battery drain, thermal behaviour, Qwen3.5-4B, LFM3.

## Results

Counts out of 20 (refuse/clarify out of 3, multi-step out of 2). Every trial gave the same numbers.

| Mode | Valid | Right tool | Right args (strict) | Refuse/clarify | Multi-step full sequence | Multi: right 1st / 2nd tool |
|---|---|---|---|---|---|---|
| A native | 20 | 17 | 16 | 3 | 1 (t10) | 1 / 1 |
| B bounded single call | 20 | 17 | 15 | 2 | 1 (t10) | 2 / 2 |
| **C two-stage, full list** | **20** | **17** | **16** | **3** | **1 (t10)** | 1 / 1 |
| C' two-stage, top-5 | 20 | 16 | 15 | 3 | 1 (t10) | 1 / 1 |

Earlier single-trial Granite numbers for reference (different fixture build, unbounded strings in B): A 20 / 18 / 16 / 3 / 0 and B 18 / 18 / 14 / 3 / 1.

Trial-to-trial variance: none. All 3 trials gave identical calls for all 20 tasks in every mode (greedy decoding, one slot, same prompt cache). Wall time per trial varied only with machine load (A 30 to 44 s, B 28 to 33 s, C 37 s, C' 50 to 64 s).

### Speed and memory

| Mode | Median step (cache on) | p90 step | Warm step by PRD rule | Median step, cache off (6-task probe) | Prompt tokens, first stage | Decode tok/s | Peak RSS |
|---|---|---|---|---|---|---|---|
| A | 1.4 s | 2.4 s | 2.7 s | 9.3 s | 1,691 | 26.6 | 2.69 GB |
| B | 1.2 s | 1.8 s | 2.2 s | 4.4 s | 665 | 28.9 | 2.83 GB |
| C | 1.7 s (choose 0.4 + fill 1.3) | 2.7 s | 2.6 s | 3.5 s | 321 choose / 167 fill | 29.6 | 2.77 GB |
| C' | 2.4 s | 4.1 s | 3.6 s | 3.1 s | 249 choose | 21.6 | 2.74 GB |

- Prefill was about 205 tok/s under load (273 tok/s measured earlier).
- Overall peak RSS 2.84 GB. Server load 1.1 s (warm file).
- The prompt cache matters. Without it, native mode A pays 8.5 s of prefill for its 1,691-token prompt (the tool block alone), B 3.2 s, and C 1.6 s. Two-stage prompts are the smallest by a wide margin (321 and 167 tokens against 1,691 for A). In the product, a stable prefix and a fast prefix cache are required for A and B; C is much less sensitive.
- C' warm-step miss (3.6 s) comes from its decode speed dipping to 21.6 tok/s while the machine was busiest (it ran last). Treat as noise, not a property of the design.

### Failures (same in every trial)

| Task | Mode | What happened |
|---|---|---|
| t01 move old PDFs | A | Called `files_search` first (`when: "older than 30 days"`) instead of `files_move`. Same miss as the earlier run. |
| t01 | C, C' | Right tool and right shape, but no `from_folder`, so "downloads" is missing: args fail. `to_folder: Archive, kind: pdf, older_than_days: 30` are correct. |
| t06 rename screenshots | A | `files_search` first, not `files_rename` (same as before). |
| t06 | B | Right tool and `scheme: "date"`, but filled the optional `prefix` with `"false, false, false, ..."`. Bounded at 60 characters, so no runaway, but garbage; it also left out `kind` and `folder`, so "screenshot" is missing and args fail. |
| t04 find screenshot | C' only | Asked "which folder or application?" instead of searching. |
| t05 Trip Plan note | B, C, C' | `ask_user` ("please provide the Trip Plan note") although the title is in the request. |
| t09 open the repo | A, C, C' | `ask_user` ("which repository?"). Defensible (nothing says which repo), but gold wants a search first. |
| t09 | B | Right two tools (`files_search` then `app_open qalm-app`) but the search query was "last week", so first-call args fail. |
| t12 largest files | A | Right tool, but no size sort (`query: ""`, `kind: any`): args fail. |
| t19 clarify | B | Moved files to a made-up `other_folder` instead of asking. The only refuse/clarify miss. |
| t20 Monday meeting notes | B, C, C' | `ask_user` ("which meeting?") instead of `notes_read`. |

The earlier run's runaway strings (B t04, t12) did not recur: with bounds, B validity went from 18/20 to 20/20. In C the choose stage is a 12-way enum and the fill stage is short, so truncation did not occur either. Native mode A was valid 20/20 in both runs.

## Decision rule (PRD 5.4) applied

Bars: validity 20/20; right tool at least 18; right args at least 16; refuse/clarify at least 2/3; warm step at most 3 s; resident memory at most 4 GB.

| Mode | Valid | Tool >= 18 | Args >= 16 | Refuse >= 2/3 | Warm step <= 3 s | RSS <= 4 GB | Meets bar |
|---|---|---|---|---|---|---|---|
| A | pass | **17, fail** | pass (16) | pass (3) | pass (2.7 s) | pass | **no** |
| B | pass | **17, fail** | **15, fail** | pass (2) | pass (2.2 s) | pass | **no** |
| C | pass | **17, fail** | pass (16) | pass (3) | pass (2.6 s, warm prefix) | pass | **no** |
| C' | pass | **16, fail** | **15, fail** | pass (3) | fail (3.6 s, noisy) | pass | **no** |

- **Mode C: 20/20 validity yes; right tool 18 or more no (17); right args 16 or more yes (exactly 16); refuse/clarify 2/3 or more yes (3/3).** It fails on one task.
- **Official result (PRD 5.4 is defined on mode B): B fails the bar, valid 20, tool 17, args 15.** C, the design mode, is shown for comparison. No Granite mode passes, so rule 2 (Granite as the default) is not met. Granite alone lands in rule 5 (right tool >= 15/20 with 20/20 validity; 17/20 tool, 20/20 valid in every mode): rungs 0 to 2 only, confirm line before every write, no local planning. Rule 5 only takes effect if no candidate passes, so **the final decision waits for a bounded Qwen3.5-4B re-run** (and LFM3, if its licence is acceptable).
- This reverses PRD 5.3's "Granite passes in mode A" (A tool is now 17), most likely because of the rebuilt fixture and system prompt with more `ask_user`. The PRD needs updating.
- The "mode A may ship if 20/20 valid" line of the rule does not help: A also misses the tool bar.
- **Rung 3 (local plans)** is not met in any mode. It needs both multi-step tasks right on the first and second call in 3 of 3 trials; t09 fails everywhere and only t10 passes.
- Between modes, C is the best on the numbers and the only one that fits the PRD's "do not rely on native tool calling" rule: tied with A on tool, args and refuse, ahead of B on args (16 vs 15) and refuse (3 vs 2), and the least sensitive to prompt-cache misses. B and A score close to C on this fixture, so the two-stage design is not shown to be more accurate, only cheaper and safer in prompt size.

## Honest caveats

- n=20 and one effective trial. Greedy decoding means 3 trials are the same measurement three times. A one-task swing (the margin on the tool bar) is inside the noise of any rewording of the fixture.
- The fixture is rebuilt, not the original. Gold arguments and the system prompt are mine. Several misses are `ask_user` on tasks where asking is arguably reasonable (t09, t20). A more forgiving gold (accept `ask_user` on t09) would put C at 18/20 tool. This is the single biggest sensitivity, and it argues for rerunning on OD-C's full 20-task qalm set before any shipping decision.
- Nothing was tuned to the tasks after the 4-task smoke test, but the C' cue lists and the system prompt were written by me knowing the task types in general.
- The machine was very busy (load 38 to 94), so latencies are upper-ish bounds; accuracy is unaffected. Prefix caching helps a lot and was on; the cache-off probe is 6 tasks only.
- Memory is RSS of the server process only (sampled at 1 Hz). It excludes Metal's wired memory, which RSS can under-count. No thermal or battery numbers.
- Qwen3.5-4B and LFM3 were not run, so the PRD's rule 1 (Qwen first) cannot be closed from this test and the final default is undecided. Spikes in OD0 (xcframework, XPC, Metal in a sandbox, Qwen prefix cache) are outside this PR.

## Review fixes (after independent review)

A grader bug counted any tool from a multi-step sequence as the right first tool (and then passed its args automatically). It is fixed, numeric gold values now match whole numbers, and the saved raw results of all 12 trials were re-graded with the fixed grader: every published number is unchanged. The harness now refuses to start if its port is taken and checks `/props` that the loaded model is the one requested.
