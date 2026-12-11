# Tell the administrator (config.json AdminEmail) that someone registered or re-issued a key.
# Started by portal.ps1 in the background. The key itself is never mailed.
param([Parameter(Mandatory)][string]$Email, [string]$Name, [ValidateSet('new', 'reissue')][string]$Kind = 'new')
. 'C:\Users\wakay\LocalAI\notify-lib.ps1'
try {
  $cfg = Get-Content (Join-Path $NotifyRoot 'config.json') -Raw -Encoding utf8 | ConvertFrom-Json
  if (-not $cfg.AdminEmail) { exit 0 }
  $users = @((Get-Content (Join-Path $NotifyRoot 'users.json') -Raw -Encoding utf8 | ConvertFrom-Json).users)
  $what = if ($Kind -eq 'new') { '新しく登録しました' } else { 'キーを再発行しました（以前のキーは無効になりました）' }
  $list = ($users | Sort-Object issued | ForEach-Object { "  {0}  {1}  {2}" -f $_.issued.Replace('T', ' '), $_.name, $_.email }) -join "`n"
  $body = @"
管理者さん

PC2 の登録ページで、次の人が$what。

  名前     : $Name
  メール   : $Email
  日時     : $((Get-Date).ToString('yyyy年M月d日 H:mm'))
  種類     : $(if ($Kind -eq 'new') { '新規登録（諸元・使い方のメールを本人に送信）' } else { '再発行' })

現在の登録者（$($users.Count) 名）
$list

心当たりのない登録の場合は、users.json からその人の行を消して build-caddy.ps1 を実行すると、キーが無効になります。
"@
  $subject = if ($Kind -eq 'new') { "[PC2] 新規登録: $Name ($Email)" } else { "[PC2] キー再発行: $Name ($Email)" }
  Send-LocalAIMail $cfg.AdminEmail $subject $body
  Write-NLog "admin alert ($Kind) for $Email sent to $($cfg.AdminEmail)"
} catch { Write-NLog "admin alert for $Email failed: $_" }
