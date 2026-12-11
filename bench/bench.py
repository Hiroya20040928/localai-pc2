"""PC2 model benchmark: speed, GPU fit, tool calling and exact-answer math, on the real hardware.

Usage: python bench.py [model ...]          (default: every installed model)
Talks to Ollama directly (127.0.0.1:11434) so the raw model is measured, under whatever GPU mode
the governor has selected (recorded in the result). Results are appended to bench/results.jsonl.
"""
import json
import os
import re
import sys
import time
import urllib.request

OLLAMA = os.environ.get("PC2_OLLAMA", "http://127.0.0.1:11434")
ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "results.jsonl")
STATUS = os.path.join(ROOT, "..", "status.json")

TOOLS = [
    {"type": "function", "function": {"name": "get_weather", "description": "Current weather for a city",
     "parameters": {"type": "object", "properties": {"city": {"type": "string"}, "unit": {"type": "string", "enum": ["c", "f"]}}, "required": ["city"]}}},
    {"type": "function", "function": {"name": "calculate", "description": "Evaluate a math expression exactly",
     "parameters": {"type": "object", "properties": {"expression": {"type": "string"}}, "required": ["expression"]}}},
    {"type": "function", "function": {"name": "send_email", "description": "Send an e-mail",
     "parameters": {"type": "object", "properties": {"to": {"type": "string"}, "subject": {"type": "string"}, "body": {"type": "string"}}, "required": ["to", "subject", "body"]}}},
]
TOOL_CASES = [
    ("大阪の今の天気を摂氏で教えて", "get_weather", lambda a: "大阪" in str(a.get("city", "")) or "osaka" in str(a.get("city", "")).lower()),
    ("123456789 × 987654321 を正確に計算して", "calculate", lambda a: "123456789" in str(a.get("expression", "")).replace(",", "")),
    ("tanaka@example.com に件名「会議」、本文「明日10時に変更です」でメールして", "send_email", lambda a: a.get("to") == "tanaka@example.com"),
    ("こんにちは！元気？", None, None),  # must NOT call a tool
]
MATH_CASES = [
    ("2^100 を 7 で割った余りは？最後に答えの数字だけを「答え: 」の後に書いて。", "2"),
    ("360 の正の約数の個数は？最後に答えの数字だけを「答え: 」の後に書いて。", "24"),
    ("2^20 の各桁の数字の和は？最後に答えの数字だけを「答え: 」の後に書いて。", "31"),
    ("x^2 - 14x + 45 = 0 の 2 つの解の積と和の差（積 − 和）は？最後に答えの数字だけを「答え: 」の後に書いて。", "31"),
]


def post(path, body, timeout=900):
    req = urllib.request.Request(OLLAMA + path, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def get(path):
    with urllib.request.urlopen(OLLAMA + path, timeout=30) as r:
        return json.loads(r.read().decode("utf-8"))


def mode():
    try:
        return json.load(open(STATUS, encoding="utf-8-sig")).get("mode")
    except Exception:
        return None


def chat(model, content, think=False, tools=None, num_predict=512, timeout=900):
    body = {"model": model, "stream": False, "think": think, "options": {"num_predict": num_predict, "temperature": 0},
            "messages": [{"role": "user", "content": content}]}
    if tools:
        body["tools"] = tools
    t = time.time()
    r = post("/api/chat", body, timeout)
    r["_wall"] = time.time() - t
    return r


def bench(model):
    res = {"model": model, "time": time.strftime("%Y-%m-%dT%H:%M:%S"), "mode": mode()}
    # unload everything so the load time is measured
    for m in get("/api/ps").get("models", []):
        post("/api/generate", {"model": m["name"], "keep_alive": 0})
    t = time.time()
    post("/api/generate", {"model": model, "prompt": "", "keep_alive": "10m"})
    res["load_s"] = round(time.time() - t, 1)
    ps = [m for m in get("/api/ps").get("models", []) if m["name"] == model]
    if ps:
        res["gpu_fraction"] = round(ps[0].get("size_vram", 0) / max(1, ps[0].get("size", 1)), 2)
        res["mem_gb"] = round(ps[0].get("size", 0) / 1e9, 2)
    r = chat(model, "日本の首都について、200字程度で説明してください。", think=False, num_predict=300)
    res["gen_tok_s"] = round(r.get("eval_count", 0) / max(1e-9, r.get("eval_duration", 1) / 1e9), 1)
    res["prompt_tok_s"] = round(r.get("prompt_eval_count", 0) / max(1e-9, r.get("prompt_eval_duration", 1) / 1e9), 1)
    res["sample"] = (r.get("message", {}).get("content") or "")[:80]
    # tool calling
    ok = 0
    detail = []
    for q, want, check in TOOL_CASES:
        try:
            r = chat(model, q, think=False, tools=TOOLS, num_predict=400)
            calls = r.get("message", {}).get("tool_calls") or []
            if want is None:
                good = not calls
            else:
                good = bool(calls) and calls[0]["function"]["name"] == want and check(calls[0]["function"].get("arguments") or {})
        except Exception as e:  # model without tool support
            good, calls = False, str(e)[:80]
        ok += good
        detail.append(good)
    res["tool_score"] = f"{ok}/{len(TOOL_CASES)}"
    res["tool_detail"] = detail
    # math with thinking (exact answers)
    ok, times = 0, []
    for q, ans in MATH_CASES:
        try:
            r = chat(model, q, think=True, num_predict=6000, timeout=600)
            text = r.get("message", {}).get("content") or ""
            m = re.findall(r"答え[:：]\s*\**\s*(-?\d+)", text) or re.findall(r"(-?\d+)\s*\**\s*$", text.strip())
            good = bool(m) and m[-1] == ans
            times.append(round(r["_wall"], 1))
        except Exception:
            good = False
            times.append(None)
        ok += good
    res["math_score"] = f"{ok}/{len(MATH_CASES)}"
    res["math_seconds"] = times
    with open(OUT, "a", encoding="utf-8") as f:
        f.write(json.dumps(res, ensure_ascii=False) + "\n")
    print(json.dumps(res, ensure_ascii=False), flush=True)
    return res


if __name__ == "__main__":
    models = sys.argv[1:] or [m["name"] for m in get("/api/tags").get("models", [])]
    for m in models:
        try:
            bench(m)
        except Exception as e:
            print(json.dumps({"model": m, "error": str(e)[:200]}, ensure_ascii=False), flush=True)
