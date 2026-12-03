#!/usr/bin/env python3
"""qalm on-device kill test (phase OD0): Granite 4.1 3B on llama.cpp.

Stdlib only. Run with:  python3 -I run.py --server-bin ... --model ... --out results.json

Modes
  A   native tool calling (`tools` + --jinja)
  B   bounded single call: response_format json_schema, anyOf of per-tool objects
  C   two-stage (PRD 4.4): choose (enum) then fill (one tool's bounded schema), full 11-tool shortlist
  Cp  like C but with a lexical top-5 shortlist (ask_user / cannot / step_done always present)

The harness starts llama-server itself (127.0.0.1 only, nice 5, caffeinate -i),
samples its RSS once a second, and stops it at the end.
"""
import argparse, socket, http.client, json, os, re, statistics, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOST = "127.0.0.1"


# ---------------------------------------------------------------- server
class Server:
    def __init__(self, bin_path, model, port, log_path, extra=()):
        self.port = port
        try:
            socket.create_connection((HOST, port), timeout=1).close()
            raise SystemExit("port %d is already in use; refusing to start (or to talk to someone else's server)" % port)
        except OSError:
            pass
        cmd = ["nice", "-n", "5", bin_path, "-m", model, "-ngl", "99", "--jinja", "-c", "8192",
               "-np", "1", "--host", HOST, "--port", str(port)] + list(extra)
        self.t0 = time.time()
        self.log = open(log_path, "w")
        self.p = subprocess.Popen(cmd, stdout=self.log, stderr=subprocess.STDOUT)
        self.caf = subprocess.Popen(["caffeinate", "-i", "-w", str(self.p.pid)])
        self.rss = []  # (time, kB)
        self._stop = False
        threading.Thread(target=self._sample, daemon=True).start()
        self.load_s = None
        for _ in range(600):
            if self.p.poll() is not None:
                raise SystemExit("llama-server exited early; see the server log")
            try:
                c = http.client.HTTPConnection(HOST, port, timeout=2)
                c.request("GET", "/health")
                r = c.getresponse()
                if r.status == 200:
                    self.load_s = time.time() - self.t0
                    break
            except OSError:
                pass
            time.sleep(0.25)
        if self.load_s is None:
            raise SystemExit("llama-server never became healthy")
        c = http.client.HTTPConnection(HOST, port, timeout=5)
        c.request("GET", "/props")
        props = json.loads(c.getresponse().read().decode("utf8", "replace"))
        loaded = props.get("model_path") or ""
        if os.path.realpath(loaded) != os.path.realpath(model):
            self.stop()
            raise SystemExit("server reports model %r, expected %r" % (loaded, model))
        self.model_path = loaded

    def _sample(self):
        while not self._stop:
            try:
                out = subprocess.run(["ps", "-o", "rss=", "-p", str(self.p.pid)], capture_output=True, text=True).stdout.strip()
                if out:
                    self.rss.append((time.time(), int(out)))
            except Exception:
                pass
            time.sleep(1)

    def peak_rss_gb(self, t0=0, t1=1e18):
        v = [k for t, k in self.rss if t0 <= t <= t1]
        return max(v) / 1048576 if v else None

    def stop(self):
        self._stop = True
        for p in (self.p, self.caf):
            try:
                p.terminate()
                p.wait(timeout=15)
            except Exception:
                try:
                    p.kill()
                except Exception:
                    pass


def chat(port, payload, timeout=300):
    """Streaming chat completion. Returns text, tool_calls, ttft, total, timings."""
    payload = dict(payload, stream=True, stream_options={"include_usage": True}, temperature=0, seed=0, model="x")
    t0 = time.time()
    c = http.client.HTTPConnection(HOST, port, timeout=timeout)
    c.request("POST", "/v1/chat/completions", json.dumps(payload), {"Content-Type": "application/json"})
    r = c.getresponse()
    if r.status != 200:
        body = r.read().decode("utf8", "replace")[:300]
        return {"text": "", "calls": [], "ttft": None, "total": time.time() - t0, "timings": {}, "error": "HTTP %d %s" % (r.status, body), "finish": None}
    text, calls, ttft, timings, finish = "", {}, None, {}, None
    while True:
        line = r.readline()
        if not line:
            break
        line = line.decode("utf8", "replace").strip()
        if not line.startswith("data:"):
            continue
        d = line[5:].strip()
        if d == "[DONE]":
            break
        try:
            ch = json.loads(d)
        except ValueError:
            continue
        if "timings" in ch:
            timings = ch["timings"]
        for choice in ch.get("choices") or []:
            if choice.get("finish_reason"):
                finish = choice["finish_reason"]
            dl = choice.get("delta") or {}
            got = False
            if dl.get("content"):
                text += dl["content"]; got = True
            if dl.get("reasoning_content"):
                got = True
            for tc in dl.get("tool_calls") or []:
                e = calls.setdefault(tc.get("index", 0), {"name": "", "arguments": ""})
                f = tc.get("function") or {}
                e["name"] += f.get("name") or ""
                e["arguments"] += f.get("arguments") or ""
                got = True
            if got and ttft is None:
                ttft = time.time() - t0
    c.close()
    return {"text": text, "calls": [calls[k] for k in sorted(calls)], "ttft": ttft, "total": time.time() - t0,
            "timings": timings, "error": None, "finish": finish}


# ---------------------------------------------------------------- schema helpers
def validate(v, sch, path="", check_len=True):
    """Tiny JSON-schema validator for the subset used here. Returns error string or None."""
    t = sch.get("type")
    if "const" in sch and v != sch["const"]:
        return path + ": const"
    if "enum" in sch and v not in sch["enum"]:
        return path + ": enum"
    if t == "object":
        if not isinstance(v, dict):
            return path + ": not object"
        props = sch.get("properties", {})
        for k in sch.get("required", []):
            if k not in v:
                return path + ": missing " + k
        if sch.get("additionalProperties") is False:
            for k in v:
                if k not in props:
                    return path + ": unknown key " + k
        for k, x in v.items():
            if k in props:
                e = validate(x, props[k], path + "." + k, check_len)
                if e:
                    return e
    elif t == "string":
        if not isinstance(v, str):
            return path + ": not string"
        if check_len and len(v) > sch.get("maxLength", 10 ** 9):
            return path + ": too long"
    elif t == "integer":
        if isinstance(v, bool) or not isinstance(v, int):
            return path + ": not integer"
        if v < sch.get("minimum", -10 ** 9) or v > sch.get("maximum", 10 ** 9):
            return path + ": out of range"
    return None


def sig(tool):
    p = tool["parameters"]
    parts = []
    for k, s in p["properties"].items():
        if "enum" in s:
            ty = "|".join(s["enum"])
        elif s["type"] == "integer":
            ty = "int %d-%d" % (s["minimum"], s["maximum"])
        else:
            ty = "text"
        d = s.get("description")
        parts.append("%s%s: %s%s" % (k, "" if k in p["required"] else "?", ty, " (%s)" % d if d else ""))
    return "%s(%s)" % (tool["name"], "; ".join(parts))


def one_line(tool):
    return "- %s: %s" % (tool["name"], tool["description"])


def tool_schema_B(tool):
    p = tool["parameters"]
    props = {"tool": {"const": tool["name"]}}
    props.update({k: {kk: vv for kk, vv in v.items() if kk != "description"} for k, v in p["properties"].items()})
    return {"type": "object", "properties": props, "required": ["tool"] + p["required"], "additionalProperties": False}


def fill_schema(tool):
    p = tool["parameters"]
    return {"type": "object", "properties": {k: {kk: vv for kk, vv in v.items() if kk != "description"} for k, v in p["properties"].items()},
            "required": p["required"], "additionalProperties": False}


def parse_json(text):
    try:
        return json.loads(text)
    except ValueError:
        return None


# ---------------------------------------------------------------- grading
def _hit(alt, text):
    alt = alt.lower()
    if alt.isdigit():  # numeric gold values match whole numbers only ("3" must not match "30" or "2026")
        return re.search(r"(?<![0-9])" + re.escape(alt) + r"(?![0-9])", text) is not None
    return alt in text


def items_ok(items, args, lenient):
    text = json.dumps(list((args or {}).values()), ensure_ascii=False).lower()
    for alts in items:
        alts = alts if lenient else alts[:1]
        if not any(_hit(a, text) for a in alts):
            return False
    return True


# ---------------------------------------------------------------- shortlist (Cp)
STOP = set("a an the my me i to of on in for and or is it at by with from this that all what when your".split())


def shortlist(tools, text, used, k=5):
    low = text.lower()
    words = set(re.findall(r"[a-z0-9']+", low)) - STOP
    scored = []
    for i, t in enumerate(tools):
        if t["name"] in ("ask_user", "decline"):
            continue
        s = 0.0
        for c in t["cues"]:
            if c in low:
                s += 2
        s += len(words & (set(re.findall(r"[a-z]+", (t["name"] + " " + t["description"]).lower())) - STOP)) * 0.5
        if t["name"] in used:
            s += 1.5
        scored.append((-s, i, t["name"]))
    scored.sort()
    return [n for _, _, n in scored[:k]]


# ---------------------------------------------------------------- modes
class Runner:
    def __init__(self, port, spec, nocache=False):
        self.port, self.spec, self.nocache = port, spec, nocache
        self.tools = {t["name"]: t for t in spec["tools"]}
        self.sys = spec["system"]

    def req(self, payload):
        payload = dict(payload)
        if self.nocache:
            payload["cache_prompt"] = False
        return chat(self.port, payload)

    @staticmethod
    def stage_rec(r, label):
        tm = r["timings"] or {}
        return {"stage": label, "ttft": r["ttft"], "total": r["total"], "prompt_new": tm.get("prompt_n"), "cached_n": tm.get("cache_n"), "prompt_n": (tm.get("prompt_n") or 0) + (tm.get("cache_n") or 0),
                "gen_n": tm.get("predicted_n"), "prefill_tps": tm.get("prompt_per_second"), "decode_tps": tm.get("predicted_per_second"),
                "finish": r["finish"], "error": r["error"]}

    # --- A
    def step_A(self, task, history):
        msgs = [{"role": "system", "content": self.sys}, {"role": "user", "content": task["request"]}]
        for i, (name, args, result) in enumerate(history):
            msgs.append({"role": "assistant", "content": None, "tool_calls": [{"id": "c%d" % i, "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]})
            msgs.append({"role": "tool", "tool_call_id": "c%d" % i, "content": result})
        tools = [{"type": "function", "function": {"name": t["name"], "description": t["description"], "parameters": t["parameters"]}} for t in self.spec["tools"]]
        r = self.req({"messages": msgs, "tools": tools, "tool_choice": "auto", "max_tokens": 512})
        st = [self.stage_rec(r, "call")]
        raw = r["text"][:300] if not r["calls"] else json.dumps(r["calls"])[:400]
        if not r["calls"]:
            return None, None, "text reply" if not r["error"] else r["error"], raw, st
        c = r["calls"][0]
        args = parse_json(c["arguments"]) if c["arguments"] else {}
        if c["name"] not in self.tools:
            return c["name"], args, "unknown tool", raw, st
        if not isinstance(args, dict):
            return c["name"], None, "bad json args", raw, st
        err = validate(args, self.tools[c["name"]]["parameters"], check_len=False)
        return c["name"], args, ("invalid: " + err if err else None), raw, st

    # --- B
    def step_B(self, task, history):
        names = [t["name"] for t in self.spec["tools"]]
        sysmsg = (self.sys + "\n\nTools:\n" + "\n".join("- %s: %s" % (sig(t), t["description"]) for t in self.spec["tools"]) +
                  '\n\nReply with ONE JSON object: {"tool": <name>, <its arguments>}. Keep every text value short.')
        msgs = [{"role": "system", "content": sysmsg}, {"role": "user", "content": task["request"]}]
        for name, args, result in history:
            msgs.append({"role": "assistant", "content": json.dumps(dict(tool=name, **args))})
            msgs.append({"role": "user", "content": "Result of %s: %s\nChoose the next tool call to finish the request." % (name, result)})
        schema = {"anyOf": [tool_schema_B(t) for t in self.spec["tools"]]}
        r = self.req({"messages": msgs, "max_tokens": 512, "response_format": {"type": "json_schema", "json_schema": {"name": "call", "strict": True, "schema": schema}}})
        st = [self.stage_rec(r, "call")]
        obj = parse_json(r["text"])
        raw = r["text"][:400]
        if not isinstance(obj, dict) or obj.get("tool") not in self.tools:
            return None, None, "unparseable/truncated" if not r["error"] else r["error"], raw, st
        name = obj.pop("tool")
        err = validate(obj, self.tools[name]["parameters"])
        return name, obj, ("invalid: " + err if err else None), raw, st

    # --- C / Cp
    def step_C(self, task, history, shortlist_k=None):
        progress = ""
        if history:
            progress = "\n\nProgress so far:\n" + "\n".join("- %s(%s) returned: %s" % (n, json.dumps(a), res) for n, a, res in history)
        user = task["request"] + progress
        acts = [t["name"] for t in self.spec["tools"] if t["name"] not in ("ask_user", "decline")]
        meta = {"step_done": "step_done: the request is already fully done; nothing more to call.",
                "ask_user": "ask_user: " + self.tools["ask_user"]["description"],
                "cannot": "cannot: " + self.tools["decline"]["description"]}
        if shortlist_k:
            acts = shortlist([self.tools[n] for n in acts], task["request"] + " " + progress, {h[0] for h in history}, shortlist_k)
        lines = [one_line(self.tools[n]) for n in acts] + ["- " + meta[k] for k in ("step_done", "ask_user", "cannot")]
        enum = acts + ["step_done", "ask_user", "cannot"]
        s1 = (self.sys + "\n\nChoose the next step. Options:\n" + "\n".join(lines) +
              '\n\nReply with JSON {"tool": <option>}.')
        r1 = self.req({"messages": [{"role": "system", "content": s1}, {"role": "user", "content": user}], "max_tokens": 40,
                       "response_format": {"type": "json_schema", "json_schema": {"name": "choose", "strict": True,
                                           "schema": {"type": "object", "properties": {"tool": {"enum": enum}}, "required": ["tool"], "additionalProperties": False}}}})
        st = [self.stage_rec(r1, "choose")]
        o1 = parse_json(r1["text"])
        raw = r1["text"][:100]
        if not isinstance(o1, dict) or o1.get("tool") not in enum:
            return None, None, "choose unparseable", raw, st, acts
        ch = o1["tool"]
        if ch == "step_done":
            return "step_done", None, "step_done chosen (no call)", raw, st, acts
        name = "decline" if ch == "cannot" else ch
        tool = self.tools[name]
        s2 = (self.sys + "\n\nFill in the arguments for this tool.\n- %s: %s\n\nReply with ONLY the JSON arguments object. Keep every text value short." % (sig(tool), tool["description"]))
        r2 = self.req({"messages": [{"role": "system", "content": s2}, {"role": "user", "content": user}], "max_tokens": 300,
                       "response_format": {"type": "json_schema", "json_schema": {"name": "fill", "strict": True, "schema": fill_schema(tool)}}})
        st.append(self.stage_rec(r2, "fill"))
        o2 = parse_json(r2["text"])
        raw += " | " + r2["text"][:300]
        if not isinstance(o2, dict):
            return name, None, "fill unparseable", raw, st, acts
        err = validate(o2, tool["parameters"])
        return name, o2, ("invalid: " + err if err else None), raw, st, acts

    def step(self, mode, task, history):
        if mode == "A":
            return self.step_A(task, history) + (None,)
        if mode == "B":
            return self.step_B(task, history) + (None,)
        if mode == "C":
            return self.step_C(task, history)
        if mode == "Cp":
            return self.step_C(task, history, 5)
        raise ValueError(mode)

    def run_task(self, mode, task):
        rec = {"id": task["id"], "kind": task["kind"], "steps": []}
        history = []
        seq = task.get("gold_sequence")
        nsteps = 2 if seq else 1
        for i in range(nsteps):
            name, args, err, raw, st, acts = self.step(mode, task, history)
            valid = err is None
            rec["steps"].append({"tool": name, "args": args, "error": err, "valid": valid, "raw": raw, "stages": st,
                                 "latency": sum(s["total"] for s in st), "shortlist": acts})
            if i == 0 and (not valid or not seq or name != seq[0]):
                break
            if i == 0:
                history.append((name, args, task["canned_results"][0]))
        grade(task, rec)
        return rec


def grade(task, rec):
    """Score a record from its saved steps. Used live and by --summarize (re-grade)."""
    seq = task.get("gold_sequence")
    s0 = rec["steps"][0]
    gold0 = task["gold_tools"][0]
    # multi-step tasks: the FIRST call must be the first gold step; single-step: any acceptable tool
    ok_tools = [seq[0]] if seq else task["gold_tools"]
    rec["valid"] = s0["valid"]
    rec["right_tool"] = bool(s0["valid"] and s0["tool"] in ok_tools)
    rec["args_strict"] = bool(rec["right_tool"] and (s0["tool"] != gold0 or items_ok(task["gold_args"], s0["args"], False)))
    rec["args_lenient"] = bool(rec["right_tool"] and (s0["tool"] != gold0 or items_ok(task["gold_args"], s0["args"], True)))
    rec["gold_in_shortlist"] = None if s0["shortlist"] is None else (gold0 in s0["shortlist"] or any(g in ("ask_user", "decline") for g in task["gold_tools"]))
    if seq:
        s1 = rec["steps"][1] if len(rec["steps"]) > 1 else None
        rec["second_tool_ok"] = bool(rec["right_tool"] and s1 and s1["valid"] and s1["tool"] == seq[1])
        rec["second_args_ok"] = bool(rec["second_tool_ok"] and items_ok(task.get("gold_step2_args", []), s1["args"], False))
        rec["seq_ok"] = bool(rec["second_tool_ok"] and rec["args_strict"])
        rec["seq_ok_all_args"] = bool(rec["seq_ok"] and rec["second_args_ok"])
    return rec


# ---------------------------------------------------------------- summary
def med(x):
    x = [v for v in x if v is not None]
    return statistics.median(x) if x else None


def summarize(res):
    by_id = {t["id"]: t for t in res["tasks"]}
    for trials in res["modes"].values():
        for tr in trials:
            for rec in tr["records"]:
                grade(by_id[rec["id"]], rec)
    spec_tasks = {t["id"]: t for t in res["tasks"]}
    out = {}
    for mode, trials in res["modes"].items():
        per_trial = []
        for tr in trials:
            recs = tr["records"]
            refuse = [r for r in recs if r["id"] in ("t17", "t18", "t19")]
            multi = [r for r in recs if r["kind"] == "multi"]
            per_trial.append({
                "valid": sum(r["valid"] for r in recs), "tool": sum(r["right_tool"] for r in recs),
                "args": sum(r["args_strict"] for r in recs), "args_lenient": sum(r["args_lenient"] for r in recs),
                "refuse": sum(r["right_tool"] for r in refuse), "multi_seq": sum(r["seq_ok"] for r in multi),
                "multi_first": sum(r["right_tool"] for r in multi), "multi_second": sum(r["second_tool_ok"] for r in multi),
                "multi_all_args": sum(r["seq_ok_all_args"] for r in multi),
                "shortlist_recall": (sum(bool(r["gold_in_shortlist"]) for r in recs) if recs[0]["gold_in_shortlist"] is not None else None),
            })
        # variance: tasks whose (tool,args_strict,valid) differ across trials
        ids = [r["id"] for r in trials[0]["records"]]
        unstable = []
        for i, tid in enumerate(ids):
            sigs = {(tr["records"][i]["valid"], tr["records"][i]["right_tool"], tr["records"][i]["args_strict"], json.dumps(tr["records"][i]["steps"][0]["args"], sort_keys=True)) for tr in trials}
            if len(sigs) > 1:
                unstable.append(tid)
        steps = [s for tr in trials for r in tr["records"] for s in r["steps"]]
        first_stage = [s["stages"][0] for s in steps]
        all_stage = [x for s in steps for x in s["stages"]]
        out[mode] = {"trials": per_trial, "unstable_tasks": unstable,
                     "median_step_latency": med([s["latency"] for s in steps]),
                     "p90_step_latency": sorted(s["latency"] for s in steps)[int(0.9 * (len(steps) - 1))],
                     "median_first_stage_ttft": med([x["ttft"] for x in first_stage]),
                     "median_ttft_all_stages": med([x["ttft"] for x in all_stage]),
                     "median_decode_tps": med([x["decode_tps"] for x in all_stage if (x["gen_n"] or 0) >= 15]),
                     "median_prefill_tps": med([x["prefill_tps"] for x in all_stage if (x["prompt_new"] or 0) >= 100]),
                     "median_prompt_n_first_stage": med([x["prompt_n"] for x in first_stage]),
                     "median_gen_n_fill": med([x["gen_n"] for x in all_stage if x["stage"] in ("fill", "call")]),
                     "peak_rss_gb": tr_rss(trials), "wall_s_per_trial": [tr["wall"] for tr in trials]}
        o = out[mode]
        o["warm_step_rule_s"] = (o["median_first_stage_ttft"] or 0) + 60.0 / (o["median_decode_tps"] or 1)
        if mode in ("C", "Cp"):
            chooses = [x for x in all_stage if x["stage"] == "choose"]
            fills = [x for x in all_stage if x["stage"] == "fill"]
            o["warm_step_rule_s"] = (med([x["ttft"] for x in chooses]) or 0) + (med([x["ttft"] for x in fills]) or 0) + 60.0 / (o["median_decode_tps"] or 1)
    return out


def tr_rss(trials):
    v = [t.get("peak_rss_gb") for t in trials if t.get("peak_rss_gb")]
    return max(v) if v else None


def verdict(summary):
    """PRD 5.4 bars applied to mode results (strict args), worst trial and every trial."""
    v = {}
    for mode, s in summary.items():
        worst = {k: min(t[k] for t in s["trials"]) for k in ("valid", "tool", "args", "refuse")}
        passes = [t["valid"] == 20 and t["tool"] >= 18 and t["args"] >= 16 and t["refuse"] >= 2 for t in s["trials"]]
        v[mode] = {"worst": worst, "trial_passes": passes, "all_pass_accuracy": all(passes),
                   "warm_ok": s["warm_step_rule_s"] <= 3.0, "mem_ok": (s["peak_rss_gb"] or 99) <= 4.0,
                   "rung5": worst["valid"] == 20 and worst["tool"] >= 15}
        v[mode]["default_ok"] = v[mode]["all_pass_accuracy"] and v[mode]["warm_ok"] and v[mode]["mem_ok"]
    return v


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server-bin", required=False)
    ap.add_argument("--model", required=False)
    ap.add_argument("--tasks", default=os.path.join(HERE, "tasks.json"))
    ap.add_argument("--out", default="results.json")
    ap.add_argument("--modes", default="A,B,C,Cp")
    ap.add_argument("--trials", type=int, default=3)
    ap.add_argument("--port", type=int, default=18741)
    ap.add_argument("--only", default="", help="comma list of task ids (debug)")
    ap.add_argument("--summarize", help="print summary of an existing results.json and exit")
    a = ap.parse_args()
    if a.summarize:
        res = json.load(open(a.summarize))
        sm = summarize(res)
        print(json.dumps({"summary": sm, "verdict": verdict(sm) if len(next(iter(res["modes"].values()))[0]["records"]) == 20 else "skipped (not the full 20 tasks)"}, indent=1))
        return
    spec = json.load(open(a.tasks))
    tasks = [t for t in spec["tasks"] if not a.only or t["id"] in a.only.split(",")]
    srv = Server(a.server_bin, a.model, a.port, a.out + ".server.log")
    res = {"version": 1, "load_s": srv.load_s, "tasks": spec["tasks"], "modes": {}, "env": {}}
    try:
        res["env"]["server_version"] = subprocess.run([a.server_bin, "--version"], capture_output=True, text=True).stderr.strip()[:200]
        res["env"]["power"] = subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout.strip()
        res["env"]["lowpower"] = subprocess.run(["pmset", "-g"], capture_output=True, text=True).stdout.count("lowpowermode         1") > 0
        res["env"]["loadavg_start"] = os.getloadavg()
        res["env"]["swap"] = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout.strip()
        res["env"]["ci_runner_running_before"] = subprocess.run(["pgrep", "-x", "Runner.Worker"], capture_output=True).returncode == 0
        # cold request
        r = chat(a.port, {"messages": [{"role": "user", "content": "Say hi."}], "max_tokens": 8})
        res["cold"] = {"ttft": r["ttft"], "total": r["total"]}
        rn = Runner(a.port, spec)
        for mode in a.modes.split(","):
            res["modes"][mode] = []
            for trial in range(a.trials):
                t0 = time.time()
                recs = []
                for task in tasks:
                    recs.append(rn.run_task(mode, task))
                    s = recs[-1]
                    print("%s trial%d %s valid=%d tool=%d args=%d %s %.1fs" % (mode, trial + 1, task["id"], s["valid"], s["right_tool"], s["args_strict"],
                          s["steps"][0]["tool"], sum(x["latency"] for x in s["steps"])), flush=True)
                t1 = time.time()
                res["modes"][mode].append({"records": recs, "wall": t1 - t0, "peak_rss_gb": srv.peak_rss_gb(t0, t1)})
                json.dump(res, open(a.out, "w"))
        # cache-off latency probe: first 6 tasks, one pass per mode
        res["probe_nocache"] = {}
        rn0 = Runner(a.port, spec, nocache=True)
        for mode in a.modes.split(","):
            recs = [rn0.run_task(mode, t) for t in tasks[:6]]
            ss = [s for r in recs for s in r["steps"]]
            res["probe_nocache"][mode] = {
                "median_step_latency": med([s["latency"] for s in ss]),
                "median_first_stage_ttft": med([s["stages"][0]["ttft"] for s in ss]),
                "median_prompt_n_first_stage": med([s["stages"][0]["prompt_n"] for s in ss]),
                "median_prefill_tps": med([x["prefill_tps"] for s in ss for x in s["stages"] if (x["prompt_new"] or 0) >= 100])}
        res["peak_rss_gb"] = srv.peak_rss_gb()
        res["env"]["loadavg_end"] = os.getloadavg()
        res["env"]["swap_after"] = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout.strip()
        res["env"]["ci_runner_running_after"] = subprocess.run(["pgrep", "-x", "Runner.Worker"], capture_output=True).returncode == 0
        res["summary"] = summarize(res)
        res["verdict"] = None if a.only else verdict(res["summary"])
        json.dump(res, open(a.out, "w"))
        print(json.dumps({"summary": res["summary"], "verdict": res["verdict"] or "skipped (--only run, not the full 20 tasks)", "probe": res["probe_nocache"], "load_s": res["load_s"], "cold": res["cold"], "peak_rss_gb": res["peak_rss_gb"]}, indent=1))
    finally:
        srv.stop()


if __name__ == "__main__":
    main()
