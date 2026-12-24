# Runner e2e of one master commit built with the WebRTC fork at the head under test ("head") against the released
# 1.5.5 build ("old"). The host is the runner's own account running `--server`, the controller a second local account.
# They meet through a temporary rendezvous/relay server elsewhere. Prints no ID, address or password; the logs leave the
# runner encrypted.
$ErrorActionPreference = 'Stop'
function Step($n) { Write-Output "`n===== $n" }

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

$ip = $env:RD_SERVER_IP
$key = $env:RD_SERVER_KEY
if (-not $ip -or -not $key) { throw 'server address or key missing' }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$serverOptions = "rendezvous_server = ''`nnat_type = 0`nserial = 0`n`n[options]`ncustom-rendezvous-server = '${ip}:48116'`nrelay-server = '${ip}:48117'`nkey = '$key'`nenable-lan-discovery = 'N'`nenable-check-update = 'N'`n"
$localOptions = "[options]`nenable-webrtc = 'Y'`nenable-udp-punch = 'N'`nenable-ipv6-punch = 'N'`nenable-tcp-punch = 'N'`n"
$ctlRoot = 'C:\Users\e2ectl\AppData\Roaming\RustDesk'
$hostRoot = "$env:APPDATA\RustDesk"
$out = "$env:RUNNER_TEMP\out"
New-Item -ItemType Directory -Force $out | Out-Null
$results = New-Object System.Collections.ArrayList
function Res($t) { [void]$results.Add($t); Write-Output "RESULT $t" }
$hostPw = 'Rd' + [guid]::NewGuid().ToString('N').Substring(0, 14)
$ctlPw = 'Aa1!' + [guid]::NewGuid().ToString('N')
Write-Output "::add-mask::$hostPw"; Write-Output "::add-mask::$ctlPw"
$hostId = $null
$ctlUser = 'e2ectl'
$script:hostExe = $null
try {
Step 'the public rendezvous names resolve to this machine'
foreach ($h in 'rs-ny', 'rs-sg', 'rs-cn', 'rs-ph', 'api', 'admin') { Add-Content -Path C:\Windows\System32\drivers\etc\hosts -Value "127.0.0.1 $h.rustdesk.com" }

Step 'unpack both builds where both accounts can run them'
$p = Start-Process msiexec.exe -ArgumentList '/a', "`"$env:RD_MSI`"", '/qn', 'TARGETDIR=C:\rd-old-msi' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "msiexec $($p.ExitCode)" }
$oldExe = (Get-ChildItem C:\rd-old-msi -Recurse -Filter rustdesk.exe | Select-Object -First 1).FullName
if (-not $oldExe) { throw 'unpack failed' }
icacls C:\rd-old-msi /grant '*S-1-5-32-545:(OI)(CI)RX' /T /Q | Out-Null
Copy-Item $env:RD_HEAD C:\rd-head -Recurse
$headExe = (Get-ChildItem C:\rd-head -Recurse -Filter rustdesk.exe | Select-Object -First 1).FullName
if (-not $headExe) { throw 'no head build' }
icacls C:\rd-head /grant '*S-1-5-32-545:(OI)(CI)RX' /T /Q | Out-Null
function Label($exe) { if ($exe -eq $headExe) { 'head' } else { '1.5.5' } }
Write-Output "head build: $((Get-Item $headExe).VersionInfo.ProductVersion), library $((Get-FileHash (Join-Path (Split-Path $headExe) 'librustdesk.dll') -Algorithm SHA256).Hash.Substring(0, 16))"

Step 'time service on this image (read before it is stopped)'
try { w32tm /query /configuration 2>$null | Select-String 'MaxAllowedPhaseOffset|SpecialPollInterval|^Type' | ForEach-Object { $_.Line.Trim() } } catch { Write-Output 'w32tm query failed' }
Get-Service w32time, vmictimesync -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name): $($_.Status)" }

function Kill-All { Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }; Start-Sleep 2 }
function Kill-Ctl {
    Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" | Where-Object { $_.CommandLine -match '--file-transfer|--connect' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep 3
}
function Count($root, $pattern) {
    @(Get-ChildItem "$root\log" -Recurse -File -Filter *.log -ErrorAction SilentlyContinue |
        Select-String -Pattern $pattern -ErrorAction SilentlyContinue).Count
}
function Snapshot {
    [ordered]@{
        established  = Count $ctlRoot 'used to establish WebRTC connection'
        relay        = Count $ctlRoot 'used to establish Relay connection'
        firstFrame   = Count $ctlRoot 'Received first video frame'
        ctlReset     = Count $ctlRoot 'Reset by the peer|Connection closed'
        ctlClockErr  = Count $ctlRoot 'ErrInvalidSystemTime'
        ctlFailed    = Count $ctlRoot 'peer connection state: failed'
        hostOpened   = Count $hostRoot 'Connection opened'
        hostClosed   = Count $hostRoot 'Connection closed'
        hostClockErr = Count $hostRoot 'ErrInvalidSystemTime'
        hostFailed   = Count $hostRoot 'peer connection state: failed'
    }
}
function Diff($a, $b) { $d = ($a.Keys | ForEach-Object { $x = $b[$_] - $a[$_]; if ($x -ne 0) { "$_ +$x" } }) -join ', '; if ($d) { $d } else { 'no new line' } }
function Transport($a, $b) {
    $t = @(); if ($b.established -gt $a.established) { $t += 'WebRTC' }; if ($b.relay -gt $a.relay) { $t += 'Relay' }
    if ($t.Count) { $t -join '+' } else { 'none' }
}

Step 'host: runner account, permanent password'
New-Item -ItemType Directory -Force "$hostRoot\config" | Out-Null
[IO.File]::WriteAllText("$hostRoot\config\RustDesk.toml", "password = '$hostPw'`n", $utf8)
[IO.File]::WriteAllText("$hostRoot\config\RustDesk2.toml", $serverOptions + "verification-method = 'use-permanent-password'`napprove-mode = 'password'`n", $utf8)
[IO.File]::WriteAllText("$hostRoot\config\RustDesk_local.toml", $localOptions, $utf8)
function Start-HostBuild($exe) {
    if ($script:hostExe -eq $exe) { return }
    Kill-All
    Start-Process $exe -ArgumentList '--server' -WorkingDirectory (Split-Path $exe) | Out-Null
    $script:hostExe = $exe
    if (-not $script:hostId) {
        $deadline = (Get-Date).AddSeconds(120)
        while ((Get-Date) -lt $deadline) {
            if (Select-String -Path "$hostRoot\config\RustDesk.toml" -Pattern '^key_confirmed = true' -Quiet -ErrorAction SilentlyContinue) {
                Start-Process $exe -ArgumentList '--get-id' -RedirectStandardOutput "$env:RUNNER_TEMP\id.txt" -NoNewWindow -Wait
                $script:hostId = (Get-Content "$env:RUNNER_TEMP\id.txt" -Raw).Trim()
                if ($script:hostId -match '^\d+$') { break }
            }
            Start-Sleep 2
        }
        if ($script:hostId -notmatch '^\d+$') { throw 'host did not register with the rendezvous server' }
        Write-Output "::add-mask::$($script:hostId)"
    } else { Start-Sleep 15 }
    Write-Output "host is the $(Label $exe) build"
}
Start-HostBuild $headExe
$hostId = $script:hostId
Write-Output 'host registered'

Step 'controller: second local account, WebRTC only'
New-LocalUser -Name $ctlUser -Password (ConvertTo-SecureString $ctlPw -AsPlainText -Force) -PasswordNeverExpires | Out-Null
[Lw]::Start($ctlUser, $ctlPw, 'cmd.exe /c exit', 'C:\Windows', $true) | Out-Null
New-Item -ItemType Directory -Force "$ctlRoot\config\peers" | Out-Null
[IO.File]::WriteAllText("$ctlRoot\config\RustDesk2.toml", $serverOptions, $utf8)
[IO.File]::WriteAllText("$ctlRoot\config\RustDesk_local.toml", $localOptions, $utf8)

Step 'test files'
New-Item -ItemType Directory -Force C:\rd-src, C:\rd-dst, C:\Users\e2ectl\recv | Out-Null
icacls C:\Users\e2ectl\recv /grant "${ctlUser}:(OI)(CI)F" /Q | Out-Null
icacls C:\rd-src /grant '*S-1-5-32-545:(OI)(CI)RX' /Q | Out-Null
$rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $buf = New-Object byte[] (16MB)
$fs = [IO.File]::Create('C:\rd-src\f64.bin'); for ($i = 0; $i -lt 4; $i++) { $rng.GetBytes($buf); $fs.Write($buf, 0, $buf.Length) }; $fs.Close()
$fs = [IO.File]::Create('C:\rd-src\big.bin'); for ($i = 0; $i -lt 224; $i++) { $rng.GetBytes($buf); $fs.Write($buf, 0, $buf.Length) }; $fs.Close()
$sha64 = (Get-FileHash C:\rd-src\f64.bin -Algorithm SHA256).Hash
Write-Output "files: 64 MiB and $([math]::Round((Get-Item C:\rd-src\big.bin).Length / 1MB)) MiB"

function Seed($dir, $remote, $local) {
    $r = $remote.Replace('\', '\\'); $l = $local.Replace('\', '\\')
    if ($dir -eq 'down') { $jobs = 'write_jobs'; $isRemote = 'true' } else { $jobs = 'read_jobs'; $isRemote = 'false' }
    $job = '{"id":1,"remote":"' + $r + '","to":"' + $l + '","show_hidden":false,"file_num":0,"is_remote":' + $isRemote + ',"auto_start":true}'
    [IO.File]::WriteAllText("$ctlRoot\config\peers\$hostId.toml", "[info]`nusername = 'runneradmin'`nhostname = 'host'`nplatform = 'Windows'`n`n[transfer]`n$jobs = ['$job']`n", $utf8)
}
function Size($p) { if (Test-Path $p) { (Get-Item $p).Length } elseif (Test-Path "$p.download") { (Get-Item "$p.download").Length } else { 0 } }
function Start-Ctl($exe, $mode) { [Lw]::Start($ctlUser, $ctlPw, "`"$exe`" --$mode $hostId --password $hostPw", (Split-Path $exe), $false) | Out-Null }

# One 64 MiB file through a file-transfer session. down = host -> controller, up = controller -> host.
function Run-Transfer($name, $hostBuild, $ctlBuild, $dir) {
    Start-HostBuild $hostBuild; Kill-Ctl
    if ($dir -eq 'down') { $dst = 'C:\Users\e2ectl\recv\x.bin'; Seed down 'C:\rd-src\f64.bin' $dst } else { $dst = 'C:\rd-dst\x.bin'; Seed up $dst 'C:\rd-src\f64.bin' }
    Remove-Item $dst, "$dst.download", "$dst.digest" -Force -ErrorAction SilentlyContinue
    $s0 = Snapshot
    Start-Ctl $ctlBuild 'file-transfer'
    $t0 = $null; $t1 = $null; $deadline = (Get-Date).AddSeconds(240)
    while ((Get-Date) -lt $deadline) {
        if (-not $t0 -and (Size $dst) -gt 0) { $t0 = Get-Date }
        if (Test-Path $dst) { $t1 = Get-Date; if (-not $t0) { $t0 = $t1 }; break }
        Start-Sleep -Milliseconds 200
    }
    Start-Sleep 1
    $s1 = Snapshot
    $same = $false; if ($t1) { $same = ((Get-FileHash $dst -Algorithm SHA256).Hash -eq $sha64) }
    $secs = if ($t1) { [math]::Round(($t1 - $t0).TotalSeconds, 1) } else { -1 }
    Kill-Ctl
    Remove-Item $dst, "$dst.download", "$dst.digest" -Force -ErrorAction SilentlyContinue
    $v = if ($same -and (Transport $s0 $s1) -eq 'WebRTC') { 'PASS' } else { 'FAIL' }
    Res "$v $name [host $(Label $hostBuild), controller $(Label $ctlBuild), $dir 64 MiB]: arrived=$([bool]$t1) sha256 equal=$same transport=$(Transport $s0 $s1) $secs s; $(Diff $s0 $s1)"
}
# A remote-desktop session held for 20 s.
function Run-Session($name, $hostBuild, $ctlBuild) {
    Start-HostBuild $hostBuild; Kill-Ctl
    Remove-Item "$ctlRoot\config\peers\$hostId.toml" -Force -ErrorAction SilentlyContinue
    $s0 = Snapshot
    Start-Ctl $ctlBuild 'connect'
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) { if ((Count $ctlRoot 'Received first video frame') -gt $s0.firstFrame) { break }; Start-Sleep 1 }
    $s1 = Snapshot
    Start-Sleep 20
    $s2 = Snapshot
    Kill-Ctl
    $video = $s1.firstFrame -gt $s0.firstFrame
    $v = if ($video -and (Transport $s0 $s1) -eq 'WebRTC' -and $s2.ctlReset -eq $s1.ctlReset -and $s2.hostClosed -eq $s1.hostClosed) { 'PASS' } else { 'FAIL' }
    Res "$v $name [host $(Label $hostBuild), controller $(Label $ctlBuild)]: video=$video transport=$(Transport $s0 $s1); during the next 20 s: $(Diff $s1 $s2)"
}
# A long download during which the system clock is set back 2 s forty times, about once a second.
function Run-Steps($name, $build) {
    Start-HostBuild $build; Kill-Ctl
    $dst = 'C:\Users\e2ectl\recv\big.bin'
    Remove-Item $dst, "$dst.download", "$dst.digest" -Force -ErrorAction SilentlyContinue
    Seed down 'C:\rd-src\big.bin' $dst
    $s0 = Snapshot
    Start-Ctl $build 'file-transfer'
    $deadline = (Get-Date).AddSeconds(120)
    while ((Get-Date) -lt $deadline) { if ((Size $dst) -gt 8MB) { break }; Start-Sleep 1 }
    $s1 = Snapshot
    if ((Size $dst) -le 8MB) { Res "FAIL $name [$(Label $build)]: the transfer did not start; $(Diff $s0 $s1)"; Kill-Ctl; return }
    $a0 = Size $dst; Start-Sleep 6; $a1 = Size $dst
    $s2 = Snapshot
    Stop-Service w32time -Force -ErrorAction SilentlyContinue
    Stop-Service vmictimesync -Force -ErrorAction SilentlyContinue
    $mPrev = Size $dst; $lines = @(); $stalled = 0
    for ($n = 1; $n -le 40; $n++) {
        Set-Date -Adjust ([TimeSpan]::FromSeconds(-2)) | Out-Null
        Start-Sleep -Milliseconds 900
        if ($n % 10 -eq 0) { $m = Size $dst; $lines += "steps $($n - 9)-${n}: +$([math]::Round(($m - $mPrev) / 1MB)) MiB"; $mPrev = $m }
    }
    $s3 = Snapshot
    for ($k = 1; $k -le 4; $k++) { Start-Sleep 10; $m = Size $dst; if ($m -eq $mPrev -and -not (Test-Path $dst)) { $stalled++ }; $lines += "+$($k * 10) s: +$([math]::Round(($m - $mPrev) / 1MB)) MiB"; $mPrev = $m }
    $s4 = Snapshot
    Set-Date -Adjust ([TimeSpan]::FromSeconds(80)) | Out-Null
    Start-Service vmictimesync -ErrorAction SilentlyContinue
    Start-Service w32time -ErrorAction SilentlyContinue
    w32tm /resync /force 2>$null | Out-Null
    $hits = ($s4.ctlClockErr - $s2.ctlClockErr) + ($s4.hostClockErr - $s2.hostClockErr)
    Res "INFO $name [host and controller $(Label $build), download of a 3.5 GiB file]: transport=$(Transport $s0 $s1); 6 s before the steps +$([math]::Round(($a1 - $a0) / 1MB)) MiB; ErrInvalidSystemTime lines $hits; 10 s periods without growth after the steps $stalled of 4; during the 40 steps: $(Diff $s2 $s3); in the 40 s after: $(Diff $s3 $s4); $($lines -join ', ')"
    Kill-Ctl
    Remove-Item $dst, "$dst.download", "$dst.digest" -Force -ErrorAction SilentlyContinue
}

Step 'head build on both sides'
Run-Session '1 session' $headExe $headExe
if ((Count $ctlRoot 'rendezvous server:') -eq 0 -or (Count $ctlRoot 'rendezvous server:.*rustdesk\.com') -gt 0) { throw 'configuration not in effect, stopping' }
Run-Transfer '2a transfer' $headExe $headExe 'down'
Run-Transfer '2b transfer' $headExe $headExe 'up'
Step 'released 1.5.5 as the other side'
Run-Session '3a session' $headExe $oldExe
Run-Transfer '3b transfer' $headExe $oldExe 'down'
Run-Session '4a session' $oldExe $headExe
Run-Transfer '4b transfer' $oldExe $headExe 'down'
Step 'clock steps during a download'
Run-Steps '5a clock steps, control' $oldExe
Run-Steps '5b clock steps' $headExe
Run-Steps '5c clock steps, control, second run' $oldExe
Run-Steps '5d clock steps, second run' $headExe
Run-Transfer '6 transfer after the steps' $headExe $headExe 'down'
$alive = @(Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'").Count
Res "INFO rustdesk processes at the end: $alive"
} catch {
    Res "FAIL script stopped: $($_.Exception.Message)"
} finally {
Start-Service vmictimesync -ErrorAction SilentlyContinue
Start-Service w32time -ErrorAction SilentlyContinue
w32tm /resync /force 2>$null | Out-Null
$results | Out-File -Encoding utf8 "$out\results.txt"
New-Item -ItemType Directory -Force "$out\host", "$out\controller" | Out-Null
Copy-Item "$hostRoot\log\*" "$out\host" -Recurse -Force -ErrorAction SilentlyContinue
Copy-Item "$ctlRoot\log\*" "$out\controller" -Recurse -Force -ErrorAction SilentlyContinue
$secrets = @(@($ip, $key, $hostPw, $ctlPw, $script:hostId) | Where-Object { $_ })
Get-ChildItem $out -Recurse -File | ForEach-Object {
    $t = [IO.File]::ReadAllText($_.FullName)
    foreach ($s in $secrets) { $t = $t.Replace($s, '<redacted>') }
    [IO.File]::WriteAllText($_.FullName, $t, $utf8)
}
Get-CimInstance Win32_Process -Filter "Name = 'rustdesk.exe'" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
