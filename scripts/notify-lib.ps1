# Change notices for registered users (users.json). One message per user, so no one sees other addresses.
#   Send-ChangeNotice -Id <unique id> -Subject <text> -Body <text> [-To <address>]
#     -To      : test send to that address only (not recorded as sent to everyone)
#     without -To : every user in users.json whose "notify" is not false; an Id is sent to everyone only once
# Used by notify.ps1 (manual notices) and update.ps1 (automatic updates).
$NotifyRoot = 'C:\Users\wakay\LocalAI'
. (Join-Path $NotifyRoot 'mail-lib.ps1')

function Write-NLog($m) { Add-Content (Join-Path $NotifyRoot 'logs\notify.log') ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m) -Encoding utf8 }

function Send-LocalAIMail([string]$to, [string]$subject, [string]$body) {
  $m = Get-Content (Join-Path $NotifyRoot 'mail.json') -Raw -Encoding utf8 | ConvertFrom-Json
  Add-Type -AssemblyName System.Security
  $pw = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect(
          [Convert]::FromBase64String($m.password), $null, [Security.Cryptography.DataProtectionScope]::LocalMachine))
  Send-SmtpMail -SmtpHost $m.host -Port ([int]$m.port) -User $m.user -Password $pw -From $m.from -To $to -Subject $subject -Body $body
}

function Get-NoticeText([string]$name, [string]$body, [string]$intro = 'サーバーに変更があったので、内容をお知らせします。') {
  $cfg = Get-Content (Join-Path $NotifyRoot 'config.json') -Raw -Encoding utf8 | ConvertFrom-Json
  $head = "$name さん`n`nPC2 ローカルAIサーバーの管理者です。$intro`n"
  $foot = @"

────────────────────────
接続先 URL : $($cfg.PublicUrl)
手引き(PDF): https://github.com/Hiroya20040928/localai-pc2/blob/main/docs/LocalAI-PC2-Manual.pdf

このメールは、PC2 に登録した人全員に、変更のたびに自動で送られます。
通知が不要な場合や質問は、このメールに返信してください。
"@
  return $head + "`n" + $body.Trim() + "`n" + $foot
}

function Send-ChangeNotice {
  param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Subject,
        [Parameter(Mandatory)][string]$Body, [string]$To)
  $statePath = Join-Path $NotifyRoot 'notify-state.json'
  $state = if (Test-Path $statePath) { Get-Content $statePath -Raw -Encoding utf8 | ConvertFrom-Json } else { [pscustomobject]@{ sent = [pscustomobject]@{} } }
  $users = @((Get-Content (Join-Path $NotifyRoot 'users.json') -Raw -Encoding utf8 | ConvertFrom-Json).users)
  if ($To) {
    $u = $users | Where-Object { $_.email -eq $To } | Select-Object -First 1
    $name = if ($u) { $u.name } else { '利用者' }
    Send-LocalAIMail $To "[PC2][試験送信] $Subject" (Get-NoticeText $name $Body)
    Write-NLog "test notice '$Id' sent to $To"
    return 1
  }
  if ($state.sent.PSObject.Properties.Name -contains $Id) { Write-NLog "notice '$Id' was already sent; skipped"; return 0 }
  $ok = 0; $failed = @()
  foreach ($u in $users | Where-Object { $_.email -and $_.notify -ne $false }) {
    try { Send-LocalAIMail $u.email "[PC2] $Subject" (Get-NoticeText $u.name $Body); $ok++; Start-Sleep 2 }
    catch { $failed += $u.email; Write-NLog "notice '$Id' to $($u.email) failed: $_" }
  }
  $state.sent | Add-Member -NotePropertyName $Id -NotePropertyValue ([pscustomobject]@{ at = (Get-Date).ToString('s'); sent = $ok; failed = $failed }) -Force
  $state | ConvertTo-Json -Depth 5 | Set-Content $statePath -Encoding utf8
  Write-NLog "notice '$Id' sent to $ok user(s), $($failed.Count) failed"
  return $ok
}
