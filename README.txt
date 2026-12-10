PC2 ローカル LLM サーバー 一式（2026-12-10）
==========================================

詳しくは docs\LocalAI-PC2-Manual.pdf（取扱説明書・諸元・内部解説）を参照。

■ 利用者向け
  かんたん導入   : client\install-client.ps1 を実行（powershell -ExecutionPolicy Bypass -File install-client.ps1）
                   → PowerShell を開き直して pc2 で会話、VS Code は Continue（Ctrl+L）で会話
  個人キーの発行 : https://pc2.tail5d3916.ts.net/portal （大学メール @wakayama-u.ac.jp / @g.wakayama-u.jp のみ）
  API 接続先     : https://pc2.tail5d3916.ts.net （Authorization: Bearer <個人キー>）
  Claude Code    : （接続はできるが本機では実用にならない。書類 2.3 節）
                   $env:ANTHROPIC_BASE_URL="https://pc2.tail5d3916.ts.net"; $env:ANTHROPIC_AUTH_TOKEN="<個人キー>"; $env:ANTHROPIC_API_KEY=""; claude --model qwen3:4b

■ 管理者向け
  SSH            : ssh wakay@pc2 （Tailscale の名前。LAN の番号が変わっても同じ）
  状態           : C:\Users\wakay\LocalAI\status.json, logs\governor.log
  再起動         : powershell -File C:\Users\wakay\LocalAI\restart.ps1
  キー無効化     : users.json から該当行を削除 → build-caddy.ps1
  LAN 番号の固定 : ルーター http://192.168.0.1 → DHCP サーバー → アドレス予約
                   MAC 70-85-C2-F2-F8-CE / IP 192.168.0.228

■ 構成
  docs\     取扱説明書（PDF）と原稿（HTML）
  scripts\  C:\Users\wakay\LocalAI\ に置くスクリプト一式
  config\   config.json（現在の設定）、users.template.json（空の利用者一覧 → users.json に改名）
  client\   利用者の PC 用（install-client.ps1、pc2-chat.py）
  tasks\    タスクスケジューラ定義（参照用 XML。登録は setup-tasks.ps1 / setup-update-apps.ps1 が行う）
  bin\      （リポジトリには含めない）caddy.exe を https://github.com/caddyserver/caddy/releases から取得して置く

■ 含めていないもの
  モデル本体（ollama pull で再取得）、発行済みの個人キー（users.json）、メール認証情報（mail.json）、
  キーを含む Caddyfile（build-caddy.ps1 で再生成）、ログ、状態ファイル

■ 復元手順
  1. Ollama と Tailscale を入れ、Tailscale にログイン。Startup フォルダの Ollama.lnk を削除。
  2. scripts\ と config\ の中身、bin\ フォルダを C:\Users\wakay\LocalAI\ に置き、users.template.json を users.json に改名。
  3. 管理者 PowerShell で setup-ssh.ps1 → setup-firewall-proxy.ps1 → setup-tasks.ps1 → setup-update-apps.ps1 の順に実行。
  4. build-caddy.ps1 で Caddyfile を作成、set-mail.ps1 でメール送信を設定（Gmail はアプリ パスワード）。
  5. ollama pull qwen3:4b / qwen3:8b、電源設定でスリープを「なし」に。
  6. 停電から自動起動させる場合は BIOS で Restore on AC/Power Loss = Power On。
