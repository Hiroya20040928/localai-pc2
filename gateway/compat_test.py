"""Compatibility + quality regression test: original model vs. the virtual pipeline that would replace it.

    python compat_test.py qwen3:4b pc2-smart        -> exit 0 if pc2-smart may serve requests for "qwen3:4b"

The original is called through its fixed name (<name>-original, never upgraded). Every API shape a client
may rely on is exercised on both; the candidate must pass every case the original passes, answer at least
as many quality questions correctly, and not be much slower. Results are appended to compat-results.jsonl.
"""
import json, sys, time, urllib.request, statistics, os, re

GW = os.environ.get("PC2_GATEWAY", "http://127.0.0.1:11436")
HERE = os.path.dirname(os.path.abspath(__file__))


def post(path, body, timeout=900):
    req = urllib.request.Request(GW + path, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, r.read().decode("utf-8"), dict(r.headers)


def get_json(raw):
    return json.loads(raw.strip())


def oa(model, msgs, **kw):
    return dict({"model": model, "messages": msgs}, **kw)


U = lambda t: [{"role": "user", "content": t}]
WEATHER = [{"type": "function", "function": {"name": "get_weather", "description": "Get the current weather for a city",
            "parameters": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}}]


def case_oa_plain(m):
    s, raw, _ = post("/v1/chat/completions", oa(m, U("日本の首都はどこですか。一言で。")))
    d = get_json(raw)
    c = d["choices"][0]
    assert s == 200 and d["object"] == "chat.completion" and isinstance(c["message"]["content"], str)
    assert c["finish_reason"] in ("stop", "length") and "usage" in d
    assert "東京" in c["message"]["content"], c["message"]["content"][:200]


def case_oa_stream(m):
    s, raw, h = post("/v1/chat/completions", oa(m, U("1から5まで数字だけを並べて。"), stream=True))
    chunks = [l[6:] for l in raw.splitlines() if l.startswith("data: ")]
    assert chunks[-1] == "[DONE]", chunks[-1:]
    text = "".join((json.loads(c)["choices"][0]["delta"].get("content") or "") for c in chunks[:-1] if json.loads(c).get("choices"))
    assert all(x in text for x in "12345"), text[:200]


def case_native_plain(m):
    s, raw, _ = post("/api/chat", {"model": m, "messages": U("「りんご」を英語で一語で。"), "stream": False})
    d = get_json(raw)
    assert d["done"] is True and "apple" in d["message"]["content"].lower(), d["message"]["content"][:200]


def case_native_stream(m):
    s, raw, _ = post("/api/chat", {"model": m, "messages": U("「ねこ」を英語で一語で。")})
    lines = [json.loads(l) for l in raw.splitlines() if l.strip()]
    assert lines[-1]["done"] is True
    text = "".join(l.get("message", {}).get("content", "") for l in lines)
    assert "cat" in text.lower(), text[:200]


def case_tools(m):
    s, raw, _ = post("/v1/chat/completions", oa(m, U("What's the weather in Osaka right now?"), tools=WEATHER))
    c = get_json(raw)["choices"][0]
    calls = c["message"].get("tool_calls") or []
    assert c["finish_reason"] == "tool_calls" and calls, c
    assert calls[0]["function"]["name"] == "get_weather"
    assert "osaka" in json.loads(calls[0]["function"]["arguments"]).get("city", "").lower()


def case_tool_result(m):
    msgs = U("What's the weather in Osaka right now?") + [
        {"role": "assistant", "content": "", "tool_calls": [{"id": "call_1", "type": "function", "function": {"name": "get_weather", "arguments": "{\"city\": \"Osaka\"}"}}]},
        {"role": "tool", "tool_call_id": "call_1", "name": "get_weather", "content": "{\"temp_c\": 17, \"sky\": \"rain\"}"}]
    s, raw, _ = post("/v1/chat/completions", oa(m, msgs, tools=WEATHER))
    t = get_json(raw)["choices"][0]["message"]["content"] or ""
    assert "17" in t, t[:200]


def case_json_object(m):
    s, raw, _ = post("/v1/chat/completions", oa(m, U("Return a JSON object with keys name and age for a 20-year-old named Ken."),
                                                response_format={"type": "json_object"}))
    obj = json.loads(get_json(raw)["choices"][0]["message"]["content"])
    assert isinstance(obj, dict) and "name" in obj


def case_json_schema(m):
    schema = {"type": "object", "properties": {"city": {"type": "string"}, "population_millions": {"type": "number"}},
              "required": ["city", "population_millions"]}
    s, raw, _ = post("/v1/chat/completions", oa(m, U("Tokyo's population in millions, as JSON."),
                                                response_format={"type": "json_schema", "json_schema": {"name": "x", "schema": schema}}))
    obj = json.loads(get_json(raw)["choices"][0]["message"]["content"])
    assert "city" in obj and isinstance(obj["population_millions"], (int, float)), obj


def case_native_format(m):
    s, raw, _ = post("/api/chat", {"model": m, "stream": False, "format": "json",
                                   "messages": U("Give {\"ok\": true} as JSON.")})
    assert isinstance(json.loads(get_json(raw)["message"]["content"]), dict)


def case_params(m):
    s, raw, _ = post("/v1/chat/completions", oa(m, U("Say hello."), temperature=0, seed=1, top_p=0.9, max_tokens=50))
    d = get_json(raw)
    assert d["choices"][0]["finish_reason"] in ("stop", "length")


def case_max_tokens(m):
    s, raw, _ = post("/v1/chat/completions", oa(m, U("Write a 500-word essay about the sea. /no_think"), max_tokens=20))
    d = get_json(raw)
    assert d["usage"]["completion_tokens"] <= 60 and d["choices"][0]["finish_reason"] == "length", d["usage"]


def case_multiturn(m):
    msgs = [{"role": "system", "content": "Answer briefly."}, {"role": "user", "content": "My favourite colour is green. Remember it."},
            {"role": "assistant", "content": "Got it."}, {"role": "user", "content": "What is my favourite colour? One word."}]
    s, raw, _ = post("/v1/chat/completions", oa(m, msgs))
    assert "green" in get_json(raw)["choices"][0]["message"]["content"].lower()


def case_model_name(m):
    s, raw, h = post("/v1/chat/completions", oa(m, U("hi /no_think"), max_tokens=30))
    assert get_json(raw)["model"] == m


CASES = [case_oa_plain, case_oa_stream, case_native_plain, case_native_stream, case_tools, case_tool_result,
         case_json_object, case_json_schema, case_native_format, case_params, case_max_tokens, case_multiturn, case_model_name]

QUALITY = [  # (question, regex that a correct answer matches)
    ("2^20 はいくつ？数値だけ答えて。", r"1,?048,?576"),
    ("17 × 23 を計算して、答えの数だけ書いて。", r"\b391\b"),
    ("x^2 - 5x + 6 = 0 の解をすべて答えて。", r"(?s)(?=.*\b2\b)(?=.*\b3\b)"),
    ("日本で一番高い山の名前は？", r"富士山"),
    ("光の速さは秒速約何キロメートル？", r"30\s*万|300,?000|299,?792"),
    ("「急がば回れ」の意味を一文で説明して。", r"(急|あせ|焦|安全|確実|遠回り|回り道)"),
]


def quality(m):
    ok, times = 0, []
    for q, rx in QUALITY:
        t0 = time.time()
        try:
            s, raw, _ = post("/v1/chat/completions", oa(m, U(q)))
            a = get_json(raw)["choices"][0]["message"]["content"] or ""
            ok += bool(re.search(rx, a))
        except Exception:
            pass
        times.append(time.time() - t0)
    return ok, times


def run(model):
    res = {}
    for case in CASES:
        t0 = time.time()
        try:
            case(model)
            res[case.__name__] = ["pass", round(time.time() - t0, 1)]
        except Exception as e:
            res[case.__name__] = ["FAIL " + f"{type(e).__name__}: {e}"[:300], round(time.time() - t0, 1)]
        print(f"  {model:22} {case.__name__:18} {res[case.__name__][0][:90]} ({res[case.__name__][1]}s)", flush=True)
    q, times = quality(model)
    print(f"  {model:22} quality {q}/{len(QUALITY)} median {statistics.median(times):.1f}s", flush=True)
    return res, q, times


def main():
    original, candidate = sys.argv[1], sys.argv[2]
    ref = original + "-original"
    r_ref, q_ref, t_ref = run(ref)
    r_new, q_new, t_new = run(candidate)
    # case_model_name checks the requested name comes back; the candidate is called under its own name here
    regress = [k for k in r_ref if r_ref[k][0] == "pass" and r_new[k][0] != "pass"]
    slower = statistics.median(t_new) > max(1.5 * statistics.median(t_ref), statistics.median(t_ref) + 5)
    verdict = not regress and q_new >= q_ref and not slower
    out = {"time": time.strftime("%Y-%m-%d %H:%M:%S"), "original": original, "candidate": candidate,
           "cases_original": r_ref, "cases_candidate": r_new, "quality_original": q_ref, "quality_candidate": q_new,
           "median_s_original": round(statistics.median(t_ref), 1), "median_s_candidate": round(statistics.median(t_new), 1),
           "regressions": regress, "too_slow": slower, "pass": verdict}
    with open(os.path.join(HERE, "compat-results.jsonl"), "a", encoding="utf-8") as f:
        f.write(json.dumps(out, ensure_ascii=False) + "\n")
    print(json.dumps({k: out[k] for k in ("quality_original", "quality_candidate", "median_s_original",
                                          "median_s_candidate", "regressions", "too_slow", "pass")}, ensure_ascii=False))
    sys.exit(0 if verdict else 1)


if __name__ == "__main__":
    main()
