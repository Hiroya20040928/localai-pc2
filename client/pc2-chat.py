"""PC2 ローカル LLM と会話するためのチャット画面。

使い方:  pc2                       （install-client.ps1 で入れた場合。既定モデル qwen3:4b）
         python pc2-chat.py
         pc2 qwen3:8b              （モデルを指定）
会話中のコマンド:
  /clear        会話をリセット
  /model 名前   モデルを切り替え（例: /model qwen3:8b）
  /think        考える過程を表示する／しないを切り替え
  /exit         終了（Ctrl+D、Ctrl+Z→Enter でも可）
  応答中に Ctrl+C を押すと、その応答だけ止まります。
"""
import os
import sys

from openai import OpenAI

URL = os.environ.get("PC2_URL", "https://pc2.tail5d3916.ts.net/v1")
KEY_FILE = os.path.join(os.environ.get("APPDATA", os.path.expanduser("~")), "pc2", "key.txt")


def load_key():
    """個人キーを環境変数 PC2_KEY、なければ %APPDATA%\\pc2\\key.txt から読む。どちらもなければ聞いて保存する。"""
    k = os.environ.get("PC2_KEY", "").strip()
    if not k and os.path.exists(KEY_FILE):
        k = open(KEY_FILE, encoding="utf-8").read().strip()
    if not k:
        print("個人キーが未設定です。https://pc2.tail5d3916.ts.net/portal で発行したキー（sk-pc2-…）を貼り付けてください。")
        k = input("個人キー> ").strip()
        os.makedirs(os.path.dirname(KEY_FILE), exist_ok=True)
        with open(KEY_FILE, "w", encoding="utf-8") as fh:
            fh.write(k)
        print(f"保存しました: {KEY_FILE}")
    return k
SYSTEM = "あなたは親切で有能なアシスタントです。ユーザーと同じ言語で、簡潔かつ正確に答えてください。"
MAX_TURNS = 20  # 古い会話は自動で忘れる（文脈の上限対策）

for s in (sys.stdin, sys.stdout):
    try:
        s.reconfigure(encoding="utf-8")
    except Exception:
        pass

GRAY, CYAN, RESET = "\033[90m", "\033[36m", "\033[0m"
if os.name == "nt":
    os.system("")  # Windows のコンソールで色を有効にする


def main():
    model = sys.argv[1] if len(sys.argv) > 1 else "qwen3:4b"
    show_think = False
    client = OpenAI(base_url=URL, api_key=load_key(), timeout=600)
    history = []
    print(f"PC2 チャット（{model}）  /exit で終了、/clear でリセット、/model でモデル変更")

    while True:
        try:
            text = input(f"\n{CYAN}あなた>{RESET} ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break
        if not text:
            continue
        if text in ("/exit", "/quit"):
            break
        if text == "/clear":
            history.clear()
            print("会話をリセットしました。")
            continue
        if text.startswith("/model"):
            parts = text.split(maxsplit=1)
            if len(parts) == 2:
                model = parts[1]
                print(f"モデルを {model} に切り替えました。")
            else:
                print(f"現在のモデル: {model}")
            continue
        if text == "/think":
            show_think = not show_think
            print("考える過程を" + ("表示します。" if show_think else "隠します。"))
            continue

        history.append({"role": "user", "content": text})
        history[:] = history[-MAX_TURNS * 2:]
        messages = [{"role": "system", "content": SYSTEM}] + history
        print(f"{CYAN}AI>{RESET} ", end="", flush=True)
        answer = ""
        thinking_shown = False
        try:
            stream = client.chat.completions.create(model=model, messages=messages, stream=True)
            for chunk in stream:
                if not chunk.choices:
                    continue
                d = chunk.choices[0].delta
                r = getattr(d, "reasoning", None) or getattr(d, "reasoning_content", None)
                if r:
                    if show_think:
                        print(f"{GRAY}{r}{RESET}", end="", flush=True)
                        thinking_shown = True
                    elif not answer and not thinking_shown:
                        print(f"{GRAY}（考え中…）{RESET}", end="", flush=True)
                        thinking_shown = True
                if d.content:
                    if thinking_shown and not answer:
                        print("\n" if show_think else "\r" + " " * 20 + "\r" + f"{CYAN}AI>{RESET} ", end="", flush=True)
                    answer += d.content
                    print(d.content, end="", flush=True)
            print()
        except KeyboardInterrupt:
            print(f"\n{GRAY}（中断しました）{RESET}")
        except Exception as e:
            msg = str(e)
            if "401" in msg:
                msg += "\n→ 個人キーが違うか無効です。%APPDATA%\\pc2\\key.txt を消して pc2 を起動し直すと、キーを入れ直せます。"
            elif "Connection" in msg or "timed out" in msg:
                msg += "\n→ PC2 に届いていません。ブラウザで https://pc2.tail5d3916.ts.net/portal が開けるか確かめてください。"
            print(f"\n[エラー] {msg}")
            history.pop()
            continue
        history.append({"role": "assistant", "content": answer.strip() or "（応答なし）"})


if __name__ == "__main__":
    main()
