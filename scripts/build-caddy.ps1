# Builds the Caddyfile from users.json (personal keys) and reloads Caddy without dropping connections.
# Public entry: Tailscale Funnel https://<pc2>.ts.net -> 127.0.0.1:11435. Direct LAN/campus entry: :11435.
$Root  = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfg   = Get-Content (Join-Path $Root 'config.json') -Raw | ConvertFrom-Json
$users = @(if (Test-Path (Join-Path $Root 'users.json')) { (Get-Content (Join-Path $Root 'users.json') -Raw -Encoding utf8 | ConvertFrom-Json).users | Where-Object { $_ } })
$logs  = (Join-Path $Root 'logs') -replace '\\', '/'
$ollamaPort = ($cfg.Host -split ':')[-1]
$gatewayPort = if ($cfg.GatewayPort) { $cfg.GatewayPort } else { 11436 }

$bearer = New-Object System.Text.StringBuilder; $plain = New-Object System.Text.StringBuilder
foreach ($u in $users) {
  if ($u.key -notmatch '^sk-pc2-[0-9a-f]{48}$' -or $u.email -notmatch '^[A-Za-z0-9._%+@-]+$') { continue }
  [void]$bearer.AppendLine("`t`t`"Bearer $($u.key)`" `"$($u.email)`"")
  [void]$plain.AppendLine("`t`t`"$($u.key)`" `"$($u.email)`"")
}

$caddyfile = @"
{
	admin 127.0.0.1:2019
	auto_https off
	persist_config off
}

:$($cfg.ProxyPort) {
	log {
		output file $logs/access.log {
			roll_size 10MiB
			roll_keep 5
		}
		format filter {
			wrap json
			request>headers>X-Api-Key delete
			request>headers>Authorization delete
		}
	}

	# personal key -> e-mail of its owner ("" = no valid key)
	map {http.request.header.Authorization} {localai_user_bearer} {
$($bearer.ToString())		default ""
	}
	map {http.request.header.X-Api-Key} {localai_user_xkey} {
$($plain.ToString())		default ""
	}

	route {
		# key issuing pages: open to everyone, the page itself only accepts university e-mail
		reverse_proxy /portal* 127.0.0.1:$($cfg.AdminPort)

		@nokey expression ``{localai_user_bearer} == "" && {localai_user_xkey} == ""``
		respond @nokey "unauthorized: get a personal key at $($cfg.PublicUrl)/portal and send it as Authorization: Bearer <key>" 401

		log_append user_bearer {localai_user_bearer}
		log_append user_xkey {localai_user_xkey}

		reverse_proxy /admin/* 127.0.0.1:$($cfg.AdminPort)

		# AI gateway first (aliases, pc2-* models, math tools, anti-timeout heartbeat);
		# if it is down, requests go straight to Ollama so existing users keep working
		reverse_proxy 127.0.0.1:$gatewayPort 127.0.0.1:$ollamaPort {
			lb_policy first
			lb_try_duration 3s
			lb_try_interval 250ms
			fail_duration 20s
			header_up Host 127.0.0.1
			header_up -Authorization
			header_up -X-Api-Key
			header_up X-PC2-User "{localai_user_bearer}{localai_user_xkey}"
			flush_interval -1
			transport http {
				keepalive off
				dial_timeout 2s
			}
		}
	}
}
"@
$path = Join-Path $Root 'Caddyfile'; $tmp = "$path.new"
[IO.File]::WriteAllText($tmp, $caddyfile, [Text.UTF8Encoding]::new($false))
$caddy = Join-Path $Root 'bin\caddy.exe'
$v = & $caddy validate --config $tmp --adapter caddyfile 2>&1
if ($LASTEXITCODE -ne 0) { Remove-Item $tmp; throw "Caddyfile invalid: $($v | Select-Object -Last 1)" }
Move-Item $tmp $path -Force
icacls $path /inheritance:r /grant "${env:USERNAME}:F" /grant 'SYSTEM:F' | Out-Null
# graceful reload through Caddy's local admin API; if Caddy is not running the governor starts it with this file
& $caddy reload --config $path --adapter caddyfile --address 127.0.0.1:2019 2>&1 | Out-Null
if ($LASTEXITCODE -eq 0) { "reloaded ($($users.Count) users)" } else { "written, caddy not reloaded ($($users.Count) users)" }
