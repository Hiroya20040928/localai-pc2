# Runs in the logged-on desktop session. Publishes keyboard/mouse idle time for the governor,
# which runs at boot outside the desktop session and cannot see user input itself.
$mutex = New-Object System.Threading.Mutex($false, 'Local\LocalAIInputMonitor')
if (-not $mutex.WaitOne(0)) { exit 0 }
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class LocalAIInput {
  [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
  public static uint IdleMs() {
    var l = new LASTINPUTINFO(); l.cbSize = (uint)Marshal.SizeOf(l);
    GetLastInputInfo(ref l); return unchecked((uint)Environment.TickCount - l.dwTime);
  }
}
'@
$path = 'C:\Users\wakay\LocalAI\input.json'
$tmp  = "$path.tmp"
while ($true) {
  $json = '{"idleSec":' + [int]([LocalAIInput]::IdleMs() / 1000) + ',"utc":"' + [DateTime]::UtcNow.ToString('o') + '"}'
  try { [IO.File]::WriteAllText($tmp, $json); Move-Item $tmp $path -Force } catch {}
  Start-Sleep -Seconds 1
}
