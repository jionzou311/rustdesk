# One-line change in libs/hbb_common, runner e2e on Windows. The host is the runner's own account running `--server`,
# the controller a second local account; they meet through a temporary rendezvous/relay server. Builds: this branch's
# build with the change ("patched") and the 1.5.5 release. Prints no ID, address or password; everything else goes to
# -Out, which leaves the runner encrypted.
param([string]$Pr, [string]$OldMsi, [string]$Secret, [string]$Out, [string]$XSha = '', [string]$Tag = 'win', [string]$WSha = '', [switch]$WanOnly)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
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
public static class U {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    public static string Cursor() { POINT p; GetCursorPos(out p); return p.X + " " + p.Y; }
    // The largest visible top-level window of the given processes, brought to the front: "left top right bottom", or "".
    public static string Largest(int[] pids) {
        if (pids == null) return "";
        IntPtr best = IntPtr.Zero; RECT br = new RECT(); long area = 0;
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (IsWindowVisible(h) && Array.IndexOf(pids, (int)pid) >= 0) {
                RECT r; GetWindowRect(h, out r);
                long a = (long)(r.R - r.L) * (r.B - r.T);
                if (a > area) { area = a; best = h; br = r; }
            }
            return true;
        }, IntPtr.Zero);
        if (best == IntPtr.Zero) return "";
        SetForegroundWindow(best);
        return br.L + " " + br.T + " " + br.R + " " + br.B;
    }
    // WM_CLOSE to every visible top-level window of the given processes; returns how many.
    public static int Close(int[] pids) {
        int n = 0;
        if (pids == null) return 0;
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (IsWindowVisible(h) && Array.IndexOf(pids, (int)pid) >= 0) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); n++; }
            return true;
        }, IntPtr.Zero);
        return n;
    }
}
'@

New-Item -ItemType Directory -Force $Out | Out-Null
$utf8 = New-Object Text.UTF8Encoding $false
$script:failed = $false
$hostCfg = "$env:APPDATA\RustDesk\config"
$hostLog = "$env:APPDATA\RustDesk\log"
$ctlUser = 'e2ectl'
$ctlRoot = "C:\Users\$ctlUser\AppData\Roaming\RustDesk"
$prExe = 'C:\rd-pr\rustdesk.exe'
$oldExe = 'C:\rd-old\rustdesk.exe'
$data = 'C:\e2e'
$transports = 'TCP', 'UDP', 'Relay', 'WebRTC'

function Log([string]$m) {
  $l = "$((Get-Date).ToUniversalTime().ToString('HH:mm:ss')) $m"
  Write-Host $l
  [IO.File]::AppendAllText("$Out\timeline.txt", "$l`n", $utf8)
}
function Res([string]$verdict, [string]$name, [string]$text) {
  Log "RESULT $verdict ${name}: $text"
  if ($verdict -eq 'FAIL') { $script:failed = $true }
}
function Verdict([bool]$ok) { if ($ok) { 'PASS' } else { 'FAIL' } }
function Shot([string]$name) {
  try {
    $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $bmp.Save((Join-Path $Out "$name.png"))
    $g.Dispose(); $bmp.Dispose()
  } catch { Log "   (screenshot failed: $($_.Exception.Message))" }
}
function Write-Utf8([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, $utf8) }
function Label([string]$exe) { if ($exe -eq $prExe) { 'patched' } else { '1.5.5' } }
function Count-Log([string]$dir, [string]$pat) {
  $files = @(Get-ChildItem $dir -Recurse -File -Filter *.log -ErrorAction SilentlyContinue)
  if ($files.Count -eq 0) { return 0 }
  return @($files | Select-String -SimpleMatch -Pattern $pat -ErrorAction SilentlyContinue).Count
}
function HCount([string]$pat) { Count-Log $hostLog $pat }
function CCount([string]$pat) { Count-Log "$ctlRoot\log" $pat }
# Controller-side log counters; two snapshots tell what a session logged.
function Snap {
  $h = @{}
  foreach ($t in $transports) { $h[$t] = CCount "used to establish $t connection" }
  $h['video'] = CCount 'Received first video frame'
  $h['secure'] = CCount 'secure_connection ok'
  $h['closed'] = (CCount 'Reset by the peer') + (CCount 'Peer stopped answering') + (CCount 'peer connection state: disconnected') + (CCount 'peer connection state: failed')
  $h['nojobs'] = CCount 'meta: TransferSerde { write_jobs: [], read_jobs: [] }'
  $h
}
function Typ($s0) {
  $s1 = Snap
  $typ = ($transports | Where-Object { $s1[$_] -gt $s0[$_] }) -join ' '
  if ($typ) { $typ } else { 'none' }
}
function Confirmed {
  $p = "$hostCfg\RustDesk.toml"
  if (-not (Test-Path $p)) { return $false }
  try { return [bool](Select-String -Path $p -Pattern '^key_confirmed = true' -Quiet) } catch { return $false }
}
function Procs([bool]$ctl) {
  $r = @()
  foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" -ErrorAction SilentlyContinue)) {
    $u = ''
    try { $u = (Invoke-CimMethod -InputObject $p -MethodName GetOwner -ErrorAction Stop).User } catch {}
    if (($u -eq $ctlUser) -eq $ctl) { $r += [int]$p.ProcessId }
  }
  , $r
}
function Ctl-Pids { Procs $true }
function Host-Pids { Procs $false }
function Cpu-Secs {
  $s = 0.0
  foreach ($p in @(Get-Process rustdesk -ErrorAction SilentlyContinue)) { try { $s += $p.TotalProcessorTime.TotalSeconds } catch {} }
  [Math]::Round($s, 1)
}
function Mem-Mb($pids) {
  $s = 0
  foreach ($i in $pids) { try { $s += (Get-Process -Id $i -ErrorAction Stop).WorkingSet64 } catch {} }
  [Math]::Round($s / 1MB)
}
function Sha([string]$path) { if (Test-Path $path) { (Get-FileHash $path -Algorithm SHA256).Hash.ToLower() } else { 'missing' } }

function Stop-Ctl {
  foreach ($i in (Ctl-Pids)) { Stop-Process -Id $i -Force -ErrorAction SilentlyContinue }
  Start-Sleep 2
}
# Close the controller's windows as a user would; $true when its processes are gone within $secs.
function Close-Ctl([int]$secs) {
  $n = [U]::Close([int[]](Ctl-Pids))
  $deadline = (Get-Date).AddSeconds($secs)
  while ((Get-Date) -lt $deadline) {
    if ((Ctl-Pids).Count -eq 0) { return $true }
    Start-Sleep -Milliseconds 500
  }
  Log "   the controller still runs $secs s after WM_CLOSE to $n window(s)"
  return $false
}
function Stop-Peer {
  foreach ($i in (Host-Pids)) { Stop-Process -Id $i -Force -ErrorAction SilentlyContinue }
  Start-Sleep 3
}
# Start `--server` and wait until the rendezvous server has answered it.
function Start-Peer([string]$exe) {
  $l0 = HCount 'Latency of'
  Start-Process $exe -ArgumentList '--server' -WorkingDirectory (Split-Path $exe) | Out-Null
  $deadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $deadline) {
    if (((HCount 'Latency of') -gt $l0) -and (Confirmed)) { Start-Sleep 5; $script:hostExe = $exe; return $true }
    Start-Sleep 1
  }
  return $false
}
function Restart-Peer([string]$exe) {
  Stop-Ctl
  Stop-Peer
  if (-not (Start-Peer $exe)) { Log "   the $(Label $exe) host did not come back" }
}
function Host-Alive { @(Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" | Where-Object { $_.CommandLine -match '--server' }).Count -gt 0 }
function Set-Transport([string]$mode) {
  $t = "[options]`n"
  if ($mode -eq 'webrtc') { $t += "enable-webrtc = 'Y'`nenable-udp-punch = 'N'`nenable-ipv6-punch = 'N'`nenable-tcp-punch = 'N'`n" }
  Write-Utf8 "$hostCfg\RustDesk_local.toml" $t
  Write-Utf8 "$ctlRoot\config\RustDesk_local.toml" $t
  # a session started with --relay stores force-always-relay for the peer; start every transport without it
  Remove-Item "$ctlRoot\config\peers\*.toml" -Force -ErrorAction SilentlyContinue
}
function Start-Ctl([string]$exe, [string]$mode, [string]$extra = '') {
  [Lw]::Start($ctlUser, $script:ctlPw, ("`"$exe`" --$mode $($script:tId) --password $($script:tPw) $extra").Trim(), (Split-Path $exe), $false) | Out-Null
}
# A remote-desktop session. -Keep leaves the controller running.
function Attempt([string]$name, [string]$exe, [int]$secs, [string]$extra = '', [switch]$Keep, [int]$rest = 12) {
  $s0 = Snap
  Log "== ${name}: $(Label $exe) controller connects $extra"
  Start-Ctl $exe 'connect' $extra
  $outcome = 'none'
  $deadline = (Get-Date).AddSeconds($secs)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep 1
    if ((CCount 'Received first video frame') -gt $s0['video']) { $outcome = 'video'; break }
  }
  $typ = Typ $s0
  Start-Sleep 4
  Shot $name
  if (-not $Keep) { Stop-Ctl; Start-Sleep $rest }
  Log "   outcome=$outcome transport=$typ"
  [pscustomobject]@{ Outcome = $outcome; Typ = $typ }
}
function Session-Ok([string]$name, $a, [string]$typ = '') {
  $ok = ($a.Outcome -eq 'video')
  if ($typ -and $a.Typ -ne $typ) { $ok = $false }
  Res (Verdict $ok) $name "outcome=$($a.Outcome) transport=$($a.Typ)"
}
# Put the pointer inside the session window. The session sends the move to the host, which is this same
# desktop, so the host moves the pointer to the remote position of that point: the pointer does not stay.
function Pointer-Check([string]$name, [bool]$expectMove) {
  $w = [U]::Largest([int[]]$(if ($expectMove) { Ctl-Pids } else { @($PID) }))
  $cx = 512; $cy = 400
  if ($w) { $f = $w.Split(' '); $cx = [int](([int]$f[0] + [int]$f[2]) / 2); $cy = [int](([int]$f[1] + [int]$f[3]) / 2 + 30) }
  elseif ($expectMove) { Res 'FAIL' $name 'no controller window'; return }
  $moved = $false; $detail = ''
  foreach ($d in @(@(0, 0), @(70, 40), @(-90, 30))) {
    $x = $cx + $d[0]; $y = $cy + $d[1]
    [void][U]::SetCursorPos($x, $y)
    Start-Sleep -Milliseconds 200
    [U]::mouse_event(1, 1, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 1500
    $p = [U]::Cursor().Split(' ')
    $detail += "placed ($x,$y) found ($($p[0]),$($p[1])); "
    if ([Math]::Abs([int]$p[0] - $x) -gt 4 -or [Math]::Abs([int]$p[1] - $y) -gt 4) { $moved = $true; break }
  }
  Res (Verdict ($moved -eq $expectMove)) $name ("pointer moved by the host: $moved; " + $detail)
}
function New-RandomFile([string]$path, [int]$mb) {
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  $buf = New-Object byte[] (1MB)
  $fs = [IO.File]::Create($path)
  for ($i = 0; $i -lt $mb; $i++) { $rng.GetBytes($buf); $fs.Write($buf, 0, $buf.Length) }
  $fs.Close()
}
# The file-transfer window starts a saved job by itself when the peer file holds one with auto_start.
function Seed-Job([bool]$down, [string]$remote, [string]$local) {
  $job = [ordered]@{ id = 1; remote = $remote; to = $local; show_hidden = $false; file_num = 0; is_remote = $down; auto_start = $true } | ConvertTo-Json -Compress
  $key = if ($down) { 'write_jobs' } else { 'read_jobs' }
  New-Item -ItemType Directory -Force "$ctlRoot\config\peers" | Out-Null
  Write-Utf8 "$ctlRoot\config\peers\$($script:tId).toml" "[info]`nusername = 'u'`nhostname = 'h'`nplatform = '$($script:tPlatform)'`n`n[transfer]`n$key = ['$job']`n"
}
# One file through a file-transfer session between the two local accounts.
#   $dir = down (host -> controller) | up (controller -> host)
#   $cut = '' | kill-ctl | close-ctl | kill-host : end the session $cutAfter s after the first data arrived
function Xfer([string]$name, [string]$exe, [string]$dir, [int]$mb, [string]$extra = '', [string]$cut = '', [int]$cutAfter = 4, [string]$typ = '') {
  $src = "$data\src\f$mb.bin"
  $dst = if ($dir -eq 'down') { "$data\ctl\x.bin" } else { "$data\host\x.bin" }
  Remove-Item $dst, "$dst.download", "$dst.digest" -Force -ErrorAction SilentlyContinue
  Stop-Ctl
  if ($dir -eq 'down') { Seed-Job $true $src $dst } else { Seed-Job $false $dst $src }
  $s0 = Snap; $cpu0 = Cpu-Secs
  Log "== ${name}: $(Label $exe) controller, $dir $mb MiB $extra $cut"
  Start-Ctl $exe 'file-transfer' $extra
  $t0 = $null; $t1 = $null; $peak = 0
  $deadline = (Get-Date).AddSeconds(420)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
    if (-not $t0 -and (Test-Path "$dst.download")) { $t0 = Get-Date }
    if (Test-Path $dst) { $t1 = Get-Date; if (-not $t0) { $t0 = $t1 }; break }
    if ($cut -and $t0 -and ((Get-Date) - $t0).TotalSeconds -ge $cutAfter) { break }
    $m = Mem-Mb (Host-Pids); if ($m -gt $peak) { $peak = $m }
  }
  $used = Typ $s0
  if ($cut) {
    $part = if (Test-Path "$dst.download") { [Math]::Round((Get-Item "$dst.download").Length / 1MB) } else { 0 }
    $started = [bool]$t0 -and -not $t1
    $text = "transport=$used, $part MiB had arrived; "
    $ok = $started
    if (-not $started) { $text += 'the transfer was not under way at the cut; ' }
    switch ($cut) {
      'kill-ctl' { Stop-Ctl; $text += 'controller killed; ' }
      'close-ctl' { $gone = Close-Ctl 20; $ok = $ok -and $gone; $text += "controller window closed, its processes gone within 20 s: $gone; "; Stop-Ctl }
      'kill-host' {
        Stop-Peer
        $c = $s0['closed']; $deadline = (Get-Date).AddSeconds(40)
        while ((Get-Date) -lt $deadline -and (Snap)['closed'] -le $c) { Start-Sleep 1 }
        $noticed = (Snap)['closed'] -gt $c; $alive = (Ctl-Pids).Count -gt 0
        $ok = $ok -and $alive
        $text += "host killed; the controller logged the lost connection within 40 s: $noticed; controller still running: $alive; "
        Stop-Ctl
        if (-not (Start-Peer $script:hostExe)) { $ok = $false; $text += 'the host did not come back; ' }
      }
    }
    if ($cut -ne 'kill-host') {
      Start-Sleep 8
      $alive = Host-Alive
      $c1 = Cpu-Secs; Start-Sleep 5; $c2 = Cpu-Secs
      $ok = $ok -and $alive
      $text += "host still running: $alive; host CPU in the next 5 s: $([Math]::Round($c2 - $c1, 1)) s; "
    }
    Remove-Item $dst, "$dst.download", "$dst.digest" -Force -ErrorAction SilentlyContinue
    Res (Verdict $ok) $name $text
    return
  }
  $cpu = [Math]::Round((Cpu-Secs) - $cpu0, 1)
  Start-Sleep 1
  $same = $t1 -and ((Sha $dst) -eq (Sha $src))
  $secs = if ($t1) { [Math]::Round(($t1 - $t0).TotalSeconds, 1) } else { -1 }
  $rate = if ($secs -gt 0) { [Math]::Round($mb * 1.048576 / $secs, 1) } else { 0 }
  Stop-Ctl
  Start-Sleep 6
  $ok = [bool]$same
  if ($typ -and $used -ne $typ) { $ok = $false }
  Res (Verdict $ok) $name "arrived=$([bool]$t1) sha256 equal=$([bool]$same) transport=$used, $secs s, $rate MB/s, CPU of all RustDesk processes $cpu s, host working set peak $peak MB"
  Remove-Item $dst -Force -ErrorAction SilentlyContinue
}
function Target([string]$id, [string]$pw, [string]$platform) { $script:tId = $id; $script:tPw = $pw; $script:tPlatform = $platform }
$SCAN = @{ A = 0x1E; S = 0x1F; D = 0x20; F = 0x21; G = 0x22; H = 0x23; J = 0x24; K = 0x25; L = 0x26 }
function Type-Keys([int]$n) {
  $names = @('A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L')
  for ($i = 0; $i -lt $n; $i++) {
    $c = $names[$i % $names.Count]
    [U]::keybd_event([byte][char]$c, [byte]$SCAN[$c], 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
    [U]::keybd_event([byte][char]$c, [byte]$SCAN[$c], 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 240
  }
}

try {
  $lines = @(Get-Content $Secret)
  $ip = $lines[0].Trim(); $key = $lines[1].Trim()
  if (-not $ip -or -not $key) { throw 'server address or key missing' }
  $xId = if ($lines.Count -ge 4) { $lines[2].Trim() } else { '' }
  $xPw = if ($lines.Count -ge 4) { $lines[3].Trim() } else { '' }
  $xIdA = if ($lines.Count -ge 5) { $lines[4].Trim() } else { '' }
  $script:peerPw = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 14)
  $script:ctlPw = 'Aa1!' + [guid]::NewGuid().ToString('N')
  $script:peerId = [string](Get-Random -Minimum 100000000 -Maximum 999999999)
  Write-Host "::add-mask::$script:peerPw"; Write-Host "::add-mask::$script:ctlPw"; Write-Host "::add-mask::$script:peerId"
  Target $script:peerId $script:peerPw 'Windows'

  Log "Windows $([Environment]::OSVersion.Version), screen $([Windows.Forms.Screen]::PrimaryScreen.Bounds.Size), $([Environment]::ProcessorCount) logical processors"
  New-Item -ItemType Directory -Force C:\rd-pr | Out-Null
  Copy-Item "$Pr\*" C:\rd-pr -Recurse -Force
  $p = Start-Process msiexec.exe -ArgumentList '/a', "`"$OldMsi`"", '/qn', 'TARGETDIR=C:\rd-old-msi' -Wait -PassThru
  $found = Get-ChildItem C:\rd-old-msi -Recurse -Filter rustdesk.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  $haveOld = [bool]$found
  New-Item -ItemType Directory -Force C:\rd-old | Out-Null
  if ($haveOld) {
    Copy-Item "$($found.DirectoryName)\*" C:\rd-old -Recurse -Force
  } else {
    Res 'FAIL' 'setup' "could not unpack the 1.5.5 package (msiexec exit code $($p.ExitCode)); its scenarios are skipped"
  }
  foreach ($d in 'C:\rd-pr', 'C:\rd-old') { icacls $d /grant '*S-1-5-32-545:(OI)(CI)RX' | Out-Null }
  foreach ($e in @($prExe, $oldExe) | Where-Object { Test-Path $_ }) {
    Log "$(Label $e): version $((Get-Item $e).VersionInfo.ProductVersion), librustdesk.dll sha256 $((Get-FileHash (Join-Path (Split-Path $e) 'librustdesk.dll') -Algorithm SHA256).Hash.Substring(0, 16))"
    try { New-NetFirewallRule -DisplayName "e2e $(Label $e)" -Direction Inbound -Program $e -Action Allow | Out-Null } catch {}
  }
  New-Item -ItemType Directory -Force "$data\src", "$data\ctl", "$data\host" | Out-Null
  icacls $data /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
  foreach ($mb in 64) { New-RandomFile "$data\src\f$mb.bin" $mb }
  Log "test files written; free space on C: $([Math]::Round((Get-PSDrive C).Free / 1GB)) GB"

  $serverOptions = "[options]`ncustom-rendezvous-server = '${ip}:47116'`nrelay-server = '${ip}:47117'`nkey = '$key'`nenable-lan-discovery = 'N'`nenable-check-update = 'N'`n"
  $defaults = "[options]`nshow_quality_monitor = 'Y'`n"
  if (Test-Path "$env:APPDATA\RustDesk") { Remove-Item "$env:APPDATA\RustDesk" -Recurse -Force }
  New-Item -ItemType Directory -Force $hostCfg | Out-Null
  Write-Utf8 "$hostCfg\RustDesk.toml" "id = '$script:peerId'`npassword = '$script:peerPw'`n"
  Write-Utf8 "$hostCfg\RustDesk2.toml" ($serverOptions + "verification-method = 'use-permanent-password'`napprove-mode = 'password'`nallow-hide-cm = 'Y'`n")
  New-LocalUser -Name $ctlUser -Password (ConvertTo-SecureString $script:ctlPw -AsPlainText -Force) -PasswordNeverExpires | Out-Null
  [Lw]::Start($ctlUser, $script:ctlPw, 'cmd.exe /c exit', 'C:\Windows', $true) | Out-Null
  New-Item -ItemType Directory -Force "$ctlRoot\config" | Out-Null
  Write-Utf8 "$ctlRoot\config\RustDesk2.toml" $serverOptions
  Write-Utf8 "$ctlRoot\config\RustDesk_default.toml" $defaults
  Set-Transport 'tcp'

  Set-Transport 'webrtc'
  $ok = Start-Peer $prExe
  Res (Verdict $ok) '0 registration' $(if ($ok) { 'the patched host registered with the rendezvous server' } else { 'the patched host did not register with the rendezvous server' })
  Pointer-Check '0b pointer without a session (control)' $false

  $a = Attempt '01-webrtc' $prExe 60 -Keep
  Session-Ok '1a WebRTC, patched controller -> patched host' $a 'WebRTC'
  Pointer-Check '1b WebRTC, pointer input reaches the host' $true
  Shot '01-webrtc-after-input'
  Stop-Ctl; Start-Sleep 12
  Xfer '1c WebRTC, file host -> controller' $prExe 'down' 64 -typ 'WebRTC'
  Xfer '1d WebRTC, file controller -> host' $prExe 'up' 64 -typ 'WebRTC'

  if ($haveOld) {
    $a = Attempt '02-old-to-patched' $oldExe 60
    Session-Ok '2a WebRTC, 1.5.5 controller -> patched host' $a 'WebRTC'
    Xfer '2b WebRTC, 1.5.5 controller, file host -> controller' $oldExe 'down' 64 -typ 'WebRTC'
    Xfer '2c WebRTC, 1.5.5 controller, file controller -> host' $oldExe 'up' 64 -typ 'WebRTC'
    Restart-Peer $oldExe
    $a = Attempt '03-patched-to-old' $prExe 60
    Session-Ok '3a WebRTC, patched controller -> 1.5.5 host' $a 'WebRTC'
    Xfer '3b WebRTC, 1.5.5 host, file host -> controller' $prExe 'down' 64 -typ 'WebRTC'
    Xfer '3c WebRTC, 1.5.5 host, file controller -> host' $prExe 'up' 64 -typ 'WebRTC'
  }
} catch {
  Res 'FAIL' 'script' "$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
} finally {
  Stop-Ctl
  Stop-Peer
  New-Item -ItemType Directory -Force "$Out\logs\host", "$Out\logs\controller" | Out-Null
  Copy-Item "$env:APPDATA\RustDesk\log\*" "$Out\logs\host" -Recurse -Force -ErrorAction SilentlyContinue
  Copy-Item "$ctlRoot\log\*" "$Out\logs\controller" -Recurse -Force -ErrorAction SilentlyContinue
  Log "done, failed=$script:failed"
}
if ($script:failed) { exit 1 }
