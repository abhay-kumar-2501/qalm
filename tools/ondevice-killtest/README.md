# On-device kill test (phase OD0)

Re-runs the bounded, two-stage tool-call design with Granite 4.1 3B on llama.cpp.
Method, results and verdict: `docs/ONDEVICE-OD0-RESULTS.md`. Plan: PR #81 (`docs/ONDEVICE-AGENT-PRD.md`, sections 4.4, 5.3, 5.4, 10.2).

Files
- `tasks.json`: 11 tools (JSON schema, every free string bounded), 20 tasks with gold tools and required argument substrings, canned tool results for the two multi-step tasks. Items rebuilt from memory are marked "reconstructed" in each task's `note`.
- `run.py`: stdlib-only harness. It starts `llama-server` itself (127.0.0.1 only, `nice -n 5`, `caffeinate -i`, Metal, `-ngl 99 --jinja -c 8192 -np 1`), runs modes A, B, C and Cp (3 trials each, temperature 0), samples the server's RSS once a second, and stops the server.

Pinned downloads (not committed; fetch them yourself into a fresh empty folder)

| File | URL | Size | sha256 |
|---|---|---|---|
| llama.cpp b12939, macOS arm64 | `https://github.com/ggml-org/llama.cpp/releases/download/b12939/llama-b12939-bin-macos-arm64.tar.gz` | 17,064,534 B | `040040768b96fb282c6529b8df45d4b09e63bfb94e895d550c2ef1bf3143a917` |
| Granite 4.1 3B Q4_K_M | `https://huggingface.co/ibm-granite/granite-4.1-3b-GGUF/resolve/ab4701481089b58a082ef63cc1cee738887293ff/granite-4.1-3b-Q4_K_M.gguf` | 2,099,501,664 B | `662b0626cd58f443baea23559b469df6576a81d349649c59413b36a9fb32eb29` |

The Hugging Face URL is pinned to the repo head revision (`ab4701481089...`, last modified 2026-04-20) looked up on 2026-12-03 from the HF API. The run itself used the unpinned `resolve/main` URL, so the sha256 below is the real guarantee: check it.

Rerun
```sh
D=/path/to/empty/folder        # contains the two downloaded files above
cd $D
shasum -a 256 llama-b12939-bin-macos-arm64.tar.gz granite-4.1-3b-Q4_K_M.gguf   # must match the table
mkdir -p llama-bin && tar -xzf llama-b12939-bin-macos-arm64.tar.gz -C llama-bin
cd -   # back to the repo
python3 -I tools/ondevice-killtest/run.py \
  --server-bin $D/llama-bin/llama-b12939/llama-server \
  --model $D/granite-4.1-3b-Q4_K_M.gguf --out $D/results.json --modes A,B,C,Cp --trials 3
python3 -I tools/ondevice-killtest/run.py --summarize $D/results.json   # re-grade, re-print summary and verdict
```
Use `--only t01,t09` for a quick smoke test (the 20-task verdict is skipped). The harness aborts if port 18741 is taken and checks `/props` that the loaded model is the one passed. Run on AC power with nothing heavy alongside, otherwise latencies are pessimistic. The raw `results.json` (and `results.json.server.log`) are written next to `--out`; do not commit them.
