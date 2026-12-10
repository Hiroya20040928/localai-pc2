# Interactive: stores the SMTP account used to send key confirmation mails.
# The password is encrypted with Windows DPAPI (machine scope) and the file is readable only by this user.
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
# .NET Framework defaults to old TLS; Gmail requires TLS 1.2+
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Write-Host "PC2 ローカル AI：確認メールの送信設定" -ForegroundColor Cyan
Write-Host "Gmail / 大学の Google Workspace の場合、パスワード欄には「アプリ パスワード」(16 文字) を入力します。"
$from = Read-Host '送信元メールアドレス'
$smtpHost = Read-Host 'SMTP サーバー [smtp.gmail.com]'; if (-not $smtpHost) { $smtpHost = 'smtp.gmail.com' }
$port = Read-Host 'ポート [587]'; if (-not $port) { $port = 587 }
$sec = Read-Host 'パスワード（アプリ パスワード）' -AsSecureString
$pw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)) -replace '\s', ''
Add-Type -AssemblyName System.Security
$enc = [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect(
         [Text.Encoding]::UTF8.GetBytes($pw), $null, [Security.Cryptography.DataProtectionScope]::LocalMachine))
$path = Join-Path $Root 'mail.json'
@{ host = $smtpHost; port = [int]$port; from = $from; user = $from; password = $enc } | ConvertTo-Json | Set-Content $path -Encoding utf8
icacls $path /inheritance:r /grant "${env:USERNAME}:F" /grant 'SYSTEM:F' | Out-Null

Write-Host "テストメールを $from に送信します..."
try {
  . (Join-Path $Root 'mail-lib.ps1')
  Send-SmtpMail -SmtpHost $smtpHost -Port ([int]$port) -User $from -Password $pw -From $from -To $from `
    -Subject 'PC2 ローカル AI：送信テスト' -Body 'このメールが届けば、個人キーの確認メールを送信できます。'
  Write-Host "送信成功。受信箱を確認してください。" -ForegroundColor Green
  Set-Content (Join-Path $Root 'logs\set-mail.result') 'MAIL-OK'
} catch {
  $msgs = @(); $e = $_.Exception; while ($e) { $msgs += $e.Message; $e = $e.InnerException }
  $detail = ($msgs | Select-Object -Unique) -join ' <- '
  Write-Host "送信失敗: $detail" -ForegroundColor Red
  if ($detail -match '5\.7\.9|Application-specific password required') {
    Write-Host "→ パスワードは正しいが、2 段階認証が有効なため「アプリ パスワード」(16 文字) が必要です。" -ForegroundColor Yellow
    Write-Host "  作成：https://myaccount.google.com/apppasswords （作成後、その 16 文字をここに入力）" -ForegroundColor Yellow
  } elseif ($detail -match '5\.7\.8|Username and Password not accepted|BadCredentials') {
    Write-Host "→ パスワードが受け付けられていません。通常のログインパスワードではなく「アプリ パスワード」が必要です。" -ForegroundColor Yellow
    Write-Host "  作成：https://myaccount.google.com/apppasswords（2 段階認証が有効なアカウントのみ。大学の管理者が無効にしている場合は作れません）" -ForegroundColor Yellow
  }
  Set-Content (Join-Path $Root 'logs\set-mail.result') "MAIL-FAILED: $detail"
}
Read-Host 'Enter で閉じます'
