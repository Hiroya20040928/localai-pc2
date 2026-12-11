# Mail the specifications and usage (notices\welcome.txt) to a newly registered user.
# Started by portal.ps1 in the background on a first registration; can also be run by hand (-Test adds a marker).
param([Parameter(Mandatory)][string]$Email, [switch]$Test)
$ErrorActionPreference = 'Stop'
. 'C:\Users\wakay\LocalAI\notify-lib.ps1'
try {
  $u = @((Get-Content (Join-Path $NotifyRoot 'users.json') -Raw -Encoding utf8 | ConvertFrom-Json).users) | Where-Object email -eq $Email | Select-Object -First 1
  $name = if ($u) { $u.name } else { '利用者' }
  $lines = Get-Content (Join-Path $NotifyRoot 'notices\welcome.txt') -Encoding utf8
  $subject = $lines[0].Trim()
  $body = ($lines | Select-Object -Skip 1) -join "`n"
  $cfg = Get-Content (Join-Path $NotifyRoot 'config.json') -Raw -Encoding utf8 | ConvertFrom-Json
  $models = try {
    # the gateway lists real and virtual (pc2-*) models; fall back to Ollama itself
    $tags = try { Invoke-RestMethod http://127.0.0.1:11436/api/tags -TimeoutSec 10 } catch { Invoke-RestMethod http://127.0.0.1:11434/api/tags -TimeoutSec 10 }
    ($tags.models | Where-Object { $_.name -notlike '*-prev*' } | ForEach-Object { '  ' + $_.name }) -join "`n"
  } catch { '  （一覧を取得できませんでした。手引きを参照してください）' }
  $body = $body.Replace('{MODELS}', $models).Replace('{URL}', $cfg.PublicUrl).Replace('{DATE}', (Get-Date).ToString('yyyy年M月d日'))
  if ($Test) { $subject = "[試験送信] $subject" }
  Send-LocalAIMail $Email "[PC2] $subject" (Get-NoticeText $name $body '登録いただいたサーバーの諸元と使い方をお送りします。')
  Write-NLog "welcome (specs) sent to $Email"
} catch { Write-NLog "welcome to $Email failed: $_" }
