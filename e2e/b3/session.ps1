# A real RustDesk session over WebRTC on one runner: the host is the runner's own account running
# `--server`, the controller a second local account running `--connect`. The controller's only
# window is then closed, and the script reports how long the host keeps the connection and how
# long the controller process takes to exit. Two builds of the controller alternate.
param([int] $Rounds = 3)
$ErrorActionPreference = 'Stop'
function Step($n) { Write-Output "`n===== $n  $(Get-Date -Format o)" }

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class Lw {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessWithLogonW(string user, string domain, string pw, int logonFlags,
        string app, StringBuilder cmd, int flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    // LOGON_WITH_PROFILE, CREATE_UNICODE_ENVIRONMENT.
    public static int Start(string user, string pw, string cmd, string cwd, bool wait) {
        var si = new STARTUPINFO(); si.cb = Marshal.SizeOf(si);
        PROCESS_INFORMATION pi;
        if (!CreateProcessWithLogonW(user, ".", pw, 1, null, new StringBuilder(cmd), 0x400, IntPtr.Zero, cwd, ref si, out pi))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        if (wait) WaitForSingleObject(pi.hProcess, 60000);
        CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
        return pi.dwProcessId;
    }
}
'@


Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class Wn {
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    static List<IntPtr> Find(int[] pids, List<string> names, bool flutterOnly) {
        var set = new HashSet<uint>(); foreach (var p in pids) set.Add((uint)p);
        var res = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (set.Contains(pid) && IsWindowVisible(h)) {
                var sb = new StringBuilder(256); GetClassName(h, sb, 256);
                var c = sb.ToString();
                if (!flutterOnly || c.ToUpperInvariant().StartsWith("FLUTTER")) { res.Add(h); if (names != null) names.Add(c); }
            }
            return true;
        }, IntPtr.Zero);
        return res;
    }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    // Puts the pointer into the middle of the app's window and moves it a little, as a user working in the session has it.
    public static string Enter(int[] pids) {
        var w = Find(pids, null, true);
        if (w.Count == 0) return "none";
        RECT r; GetWindowRect(w[0], out r);
        SetForegroundWindow(w[0]);
        int x = (r.L + r.R) / 2, y = (r.T + r.B) / 2;
        SetCursorPos(x, y);
        for (int i = 0; i < 6; i++) { mouse_event(0x0001, (i % 2 == 0) ? 6 : -6, (i % 2 == 0) ? 4 : -4, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(80); }
        return (r.R - r.L) + "x" + (r.B - r.T);
    }
    // Class names of every visible top-level window of the processes.
    public static string Describe(int[] pids) { var n = new List<string>(); Find(pids, n, false); return string.Join(",", n); }
    // WM_CLOSE, as the taskbar's "Close window" and Alt+F4 send, to the app's own windows.
    public static int Close(int[] pids) { var w = Find(pids, null, true); foreach (var h in w) PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); return w.Count; }
}
'@

$ip = $env:RD_SERVER_IP
$key = $env:RD_SERVER_KEY
if (-not $ip -or -not $key) { throw 'server address or key missing' }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$serverOptions = "[options]`ncustom-rendezvous-server = '${ip}:47116'`nrelay-server = '${ip}:47117'`nkey = '$key'`nenable-lan-discovery = 'N'`n"

$results = @()
$ctlRoot = 'C:\Users\e2ectl\AppData\Roaming\RustDesk'
try {
Step 'install the builds where both accounts can run them'
$root = 'C:\rd-e2e'
foreach ($v in 'base', 'pr') {
    New-Item -ItemType Directory -Force "$root\$v" | Out-Null
    Copy-Item "build-$v\*" "$root\$v" -Recurse -Force
    Get-Item "$root\$v\rustdesk.exe", "$root\$v\librustdesk.dll" | Select-Object Name, Length | Format-Table | Out-String | Write-Output
    Write-Output "$v library: $((Get-FileHash "$root\$v\librustdesk.dll" -Algorithm SHA256).Hash.Substring(0, 12))"
}
icacls $root /grant '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
$dir = "$root\base"
$exe = "$dir\rustdesk.exe"

Step 'host: runner account, permanent password'
$hostPw = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 14)
Write-Output "::add-mask::$hostPw"
$hostCfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $hostCfg | Out-Null
[IO.File]::WriteAllText("$hostCfg\RustDesk.toml", "password = '$hostPw'`n", $utf8)
[IO.File]::WriteAllText("$hostCfg\RustDesk2.toml", $serverOptions + "verification-method = 'use-permanent-password'`napprove-mode = 'password'`n", $utf8)
Start-Process $exe -ArgumentList '--server' -WorkingDirectory $dir | Out-Null
$hostId = $null
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $deadline) {
    if (Select-String -Path "$hostCfg\RustDesk.toml" -Pattern '^key_confirmed = true' -Quiet -ErrorAction SilentlyContinue) {
        Start-Process $exe -ArgumentList '--get-id' -RedirectStandardOutput "$env:RUNNER_TEMP\id.txt" -NoNewWindow -Wait
        $hostId = (Get-Content "$env:RUNNER_TEMP\id.txt" -Raw).Trim()
        if ($hostId -match '^\d+$') { break }
    }
    Start-Sleep 2
}
if ($hostId -notmatch '^\d+$') { throw 'host did not register with the rendezvous server' }
Write-Output "::add-mask::$hostId"
Write-Output 'host registered'

Step 'controller: second local account, punch off, WebRTC on'
$ctlUser = 'e2ectl'
$ctlPw = 'Aa1!' + [guid]::NewGuid().ToString('N')
Write-Output "::add-mask::$ctlPw"
New-LocalUser -Name $ctlUser -Password (ConvertTo-SecureString $ctlPw -AsPlainText -Force) -PasswordNeverExpires | Out-Null
[Lw]::Start($ctlUser, $ctlPw, 'cmd.exe /c exit', 'C:\Windows', $true) | Out-Null
New-Item -ItemType Directory -Force "$ctlRoot\config" | Out-Null
[IO.File]::WriteAllText("$ctlRoot\config\RustDesk2.toml", $serverOptions, $utf8)
[IO.File]::WriteAllText("$ctlRoot\config\RustDesk_local.toml", "[options]`nenable-webrtc = 'Y'`nenable-udp-punch = 'N'`nenable-ipv6-punch = 'N'`nenable-tcp-punch = 'N'`n", $utf8)

function Get-ControllerLog {
    Get-ChildItem "$ctlRoot\log" -Recurse -File -Filter *.log -ErrorAction SilentlyContinue |
        Select-String -Pattern 'used to establish (\w+) connection' -ErrorAction SilentlyContinue
}
function Get-FrameCount {
    @(Get-ChildItem "$ctlRoot\log" -Recurse -File -Filter *.log -ErrorAction SilentlyContinue |
        Select-String -SimpleMatch -Pattern 'Received first video frame' -ErrorAction SilentlyContinue).Count
}
function Stop-Controller {
    Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" | Where-Object {
        (Invoke-CimMethod -InputObject $_ -MethodName GetOwner).User -eq $ctlUser
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

function Get-ControllerPids {
    @(Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" | Where-Object {
        (Invoke-CimMethod -InputObject $_ -MethodName GetOwner).User -eq $ctlUser
    } | ForEach-Object { [int]$_.ProcessId })
}
# The time of the host's first "Connection closed" line stamped at or after $from, or $null.
function Get-HostClosed([DateTimeOffset] $from) {
    $best = $null
    Get-ChildItem "$env:APPDATA\RustDesk\log" -Recurse -File -Filter *.log -ErrorAction SilentlyContinue |
        Select-String -SimpleMatch -Pattern 'Connection closed' -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Line -match '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+ [+-]\d\d:\d\d)\]') {
                $t = [DateTimeOffset]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
                if ($t -ge $from -and (-not $best -or $t -lt $best.Time)) {
                    $best = [pscustomobject]@{ Time = $t; Reason = ($_.Line -replace '^.*Connection closed: ?', '') }
                }
            }
        }
    $best
}

for ($r = 1; $r -le $Rounds; $r++) {
  foreach ($v in 'base', 'pr') {
    Step "round ${r}: $v controller connects"
    $before = @(Get-ControllerLog).Count
    $framesBefore = Get-FrameCount
    [Lw]::Start($ctlUser, $ctlPw, "`"$root\$v\rustdesk.exe`" --connect $hostId --password $hostPw", "$root\$v", $false) | Out-Null
    $line = $null
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        $all = @(Get-ControllerLog)
        if ($all.Count -gt $before) { $line = $all[-1]; break }
        Start-Sleep 2
    }
    if (-not $line) { $results += "build=$v round=$r no connection within 90 s"; Stop-Controller; Start-Sleep 35; continue }
    $typ = $line.Matches[0].Groups[1].Value
    $video = 0
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if ((Get-FrameCount) -gt $framesBefore) { $video = 1; break }
        Start-Sleep 1
    }
    Start-Sleep 6
    $pids = Get-ControllerPids
    $procs = @($pids | ForEach-Object { [Diagnostics.Process]::GetProcessById($_) })
    $classes = [Wn]::Describe($pids)
    $entered = [Wn]::Enter($pids)
    Start-Sleep -Milliseconds 1500
    $t1 = [DateTimeOffset]::UtcNow
    $closed = [Wn]::Close($pids)
    $exit = 'still running after 45 s'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $allGone = $true
    foreach ($p in $procs) { if (-not $p.WaitForExit([Math]::Max(1, 45000 - [int]$sw.ElapsedMilliseconds))) { $allGone = $false } }
    if ($allGone) { $exit = '{0:N2}' -f $sw.Elapsed.TotalSeconds }
    $hc = $null
    while ($sw.Elapsed.TotalSeconds -lt 45) { $hc = Get-HostClosed ($t1.AddMilliseconds(-50)); if ($hc) { break }; Start-Sleep -Milliseconds 500 }
    if ($hc) { $hostClosed = '{0:N2}' -f ($hc.Time - $t1).TotalSeconds; $reason = $hc.Reason } else { $hostClosed = 'none in 45 s'; $reason = '-' }
    $res = "build=$v round=$r transport=$typ video=$video processes=$($pids.Count) windows=[$classes] pointer_in=$entered closed_windows=$closed host_closed_after_s=$hostClosed reason=`"$reason`" exit_after_s=$exit"
    Write-Output "RESULT $res"
    $results += $res
    Stop-Controller
    Start-Sleep 5
  }
}

} finally {
Step 'results'
$results | ForEach-Object { Write-Output "RESULT $_" }
$results | ForEach-Object { "- $_" } | Out-File -Append -Encoding utf8 $env:GITHUB_STEP_SUMMARY

}
if ($results.Count -eq 0 -or ($results -match 'no connection')) { throw 'a round did not connect' }
