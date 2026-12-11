# PC2 ローカル LLM を手元の Windows PC で使うための設定を一度に行う。
# 使い方（PowerShell で。管理者権限は不要）:
#   powershell -ExecutionPolicy Bypass -File install-client.ps1
#   powershell -ExecutionPolicy Bypass -File install-client.ps1 -Key sk-pc2-xxxx   （キーを引数で渡す場合）
# 行うこと:
#   1. Python と openai ライブラリが無ければ入れる
#   2. ターミナル用チャット（コマンド名 pc2）を入れ、どの PowerShell からも使えるようにする
#   3. 個人キーを確かめて保存する（%APPDATA%\pc2\key.txt）
#   4. VS Code があれば拡張機能 Continue を入れ、PC2 のモデルを登録する
param([string]$Key, [string]$Url = 'https://pc2.tail5d3916.ts.net')

$ErrorActionPreference = 'Stop'
$here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$appDir  = Join-Path $env:LOCALAPPDATA 'PC2'
$keyFile = Join-Path $env:APPDATA 'pc2\key.txt'
function Say($m) { Write-Host "`n== $m" -ForegroundColor Cyan }

# ---------- 1. Python ----------
Say '1/4 Python を確認しています'
function Find-Python {
    foreach ($p in @("$env:LOCALAPPDATA\Programs\Python\Python313\python.exe",
                     "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe",
                     "$env:ProgramFiles\Python313\python.exe",
                     "$env:ProgramFiles\Python312\python.exe")) { if (Test-Path $p) { return $p } }
    $py = Get-Command py -ErrorAction SilentlyContinue
    if ($py) { $p = & $py.Source -3 -c 'import sys; print(sys.executable)' 2>$null; if ($p -and (Test-Path $p)) { return $p } }
    return $null   # WindowsApps の python.exe は Microsoft Store への案内なので使わない
}
$python = Find-Python
if (-not $python) {
    Write-Host 'Python が無いので入れます（winget、数分かかります）'
    winget install --id Python.Python.3.12 -e --scope user --silent --accept-package-agreements --accept-source-agreements | Out-Host
    $python = Find-Python
    if (-not $python) { throw 'Python を入れられませんでした。https://www.python.org/downloads/ から入れて、もう一度実行してください。' }
}
Write-Host "Python: $python"
# pip コマンドは PATH が反映されるまで使えないため、python -m pip を使う
$ErrorActionPreference = 'Continue'
& $python -m pip install --disable-pip-version-check --quiet --no-warn-script-location --upgrade openai 2>$null | Out-Host
$ErrorActionPreference = 'Stop'
& $python -c 'import openai' ; if ($LASTEXITCODE) { throw 'openai ライブラリを入れられませんでした。' }
Write-Host 'openai ライブラリ: OK'

# ---------- 2. pc2 コマンド ----------
Say '2/4 ターミナル用チャット（pc2 コマンド）を入れています'
New-Item -ItemType Directory -Force $appDir | Out-Null
Copy-Item (Join-Path $here 'pc2-chat.py') $appDir -Force
Set-Content (Join-Path $appDir 'pc2.cmd') "@echo off`r`nchcp 65001 >nul`r`nset PYTHONIOENCODING=utf-8`r`n`"$python`" `"%~dp0pc2-chat.py`" %*" -Encoding ascii
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (($userPath -split ';') -notcontains $appDir) {
    [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ';' + $appDir), 'User')
    Write-Host "PATH に追加しました: $appDir"
}
$env:Path += ";$appDir"

# ---------- 3. 個人キー ----------
Say '3/4 個人キーを確認しています'
if (-not $Key -and (Test-Path $keyFile)) { $Key = (Get-Content $keyFile -Raw).Trim(); Write-Host "保存済みのキーを使います（$keyFile）" }
while ($true) {
    if (-not $Key) { $Key = (Read-Host "個人キー（sk-pc2-…。未発行なら $Url/portal で発行）").Trim() }
    if ($Key -notmatch '^sk-pc2-[0-9a-f]{48}$') { Write-Host 'キーの形式が違います（sk-pc2- に続く 48 文字）。' -ForegroundColor Yellow; $Key = $null; continue }
    try {
        Invoke-WebRequest "$Url/api/tags" -Headers @{ Authorization = "Bearer $Key" } -UseBasicParsing -TimeoutSec 20 | Out-Null
        Write-Host 'キーは有効です。PC2 に接続できました。'; break
    } catch {
        $code = $_.Exception.Response.StatusCode.value__
        if ($code -eq 401) { Write-Host 'このキーは無効です（401）。新しく発行したキーを入れてください。' -ForegroundColor Yellow; $Key = $null; continue }
        throw "PC2 に接続できません（$($_.Exception.Message)）。ブラウザで $Url/portal が開けるか確かめてください。"
    }
}
New-Item -ItemType Directory -Force (Split-Path $keyFile) | Out-Null
Set-Content $keyFile $Key -Encoding ascii -NoNewline

# ---------- 4. VS Code ----------
Say '4/4 VS Code を設定しています'
$code = Get-Command code -ErrorAction SilentlyContinue
if (-not $code) { $c = "$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd"; if (Test-Path $c) { $code = Get-Item $c } }
if ($code) {
    $ErrorActionPreference = 'Continue'
    $out = cmd /c ""$($code.Source)" --install-extension Continue.continue --force 2>nul"
    $ErrorActionPreference = 'Stop'
    $out | Select-Object -Last 1 | Out-Host
    $cdir = Join-Path $env:USERPROFILE '.continue'; New-Item -ItemType Directory -Force $cdir | Out-Null
    $cfg  = Join-Path $cdir 'config.yaml'
    if (Test-Path $cfg) { Copy-Item $cfg "$cfg.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"; Write-Host '既存の Continue 設定はバックアップしました。' }
    $yaml = @"
name: PC2
version: 1.0.0
schema: v1
models:
  - name: PC2 qwen3:4b（速い）
    provider: openai
    model: qwen3:4b
    apiBase: $Url/v1
    apiKey: $Key
    roles: [chat, edit, apply]
    capabilities: [tool_use]
    defaultCompletionOptions:
      contextLength: 8192
      maxTokens: 4096
  - name: PC2 qwen3:8b（賢い）
    provider: openai
    model: qwen3:8b
    apiBase: $Url/v1
    apiKey: $Key
    roles: [chat, edit, apply]
    capabilities: [tool_use]
    defaultCompletionOptions:
      contextLength: 8192
  - name: PC2 pc2-smart（自動調整・計算ツール付き）
    provider: openai
    model: pc2-smart
    apiBase: $Url/v1
    apiKey: $Key
    roles: [chat, edit, apply]
    defaultCompletionOptions:
      contextLength: 8192
      maxTokens: 8192
  - name: PC2 pc2-math（数学・数値計算）
    provider: openai
    model: pc2-math
    apiBase: $Url/v1
    apiKey: $Key
    roles: [chat]
    defaultCompletionOptions:
      contextLength: 8192
      maxTokens: 16384
"@
    [IO.File]::WriteAllText($cfg, $yaml, [Text.UTF8Encoding]::new($false))
    Write-Host "Continue に PC2 のモデルを登録しました（$cfg）"
} else {
    Write-Host 'VS Code が見つからないので、この手順は飛ばしました。VS Code を入れた後にもう一度実行すれば設定されます。'
}

Say '完了'
Write-Host @"
・ターミナル: PowerShell を開き直して  pc2  と打つと会話が始まります（pc2 qwen3:8b でモデル指定）。
・VS Code   : 左端の Continue アイコン（または Ctrl+L）で会話。コードを選んで Ctrl+I で書き換え依頼。
・キーを変える: $keyFile を消してから pc2 を起動するか、このスクリプトを -Key 付きで再実行。
"@
