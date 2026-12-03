<# : batch
@echo off
chcp 65001 >nul
if /I "%~dp0"=="%TEMP%\" goto :MAIN
set "TARGET=%~1"
if not defined TARGET set "TARGET=%~d0"
set "W=%TEMP%\ej_%RANDOM%.bat"
copy /Y "%~f0" "%W%" >nul 2>&1 || exit /b 1
start "" /D "%TEMP%" /min cmd /c ""%W%" "%TARGET%"
exit /b

:MAIN
set "EJECT_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -LiteralPath '%~f0' -Raw -Encoding UTF8))) '%~1'"
set "RC=%errorlevel%"
del /f /q "%~f0" >nul 2>&1
exit /b %RC%
#>

param([string]$Drive)
$ErrorActionPreference = 'SilentlyContinue'

# --- Configuration ---
# Explorer is never closed. System-critical processes are never touched.
# Shells and terminals are never closed either: killing the window the user
# launched the tool from looks like a crash and hides all output.
$ExcludeProcesses = @(
    'explorer', 'winlogon', 'csrss', 'services', 'lsass', 'svchost', 'dwm',
    'system', 'idle', 'registry', 'memory compression', 'smss', 'wininit',
    'fontdrvhost', 'audiodg', 'msmpeng', 'nissrv', 'securityhealthservice',
    'searchindexer', 'searchprotocolhost', 'searchfilterhost', 'sihost', 'taskhostw',
    'cmd', 'powershell', 'pwsh', 'conhost', 'openconsole', 'windowsterminal', 'wt',
    'bash', 'wsl', 'wslhost', 'mintty'
)
$MaxAttempts = 4
$KillWaitMs = 800
# ---------------------

if ($Drive -notmatch '^([A-Za-z])') { exit 1 }
$letter = $matches[1].ToUpperInvariant()
$root = "${letter}:\"
$dryRun = ($env:EJECT_DRY_RUN -eq '1')
$noUi = ($env:EJECT_NO_UI -eq '1')
$logPath = $env:EJECT_LOG
if (-not $logPath) { $logPath = Join-Path $env:TEMP 'eject_v1.log' }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

function Write-Log([string]$message) {
    Write-Host $message
    if ($logPath) {
        Add-Content -LiteralPath $logPath -Value ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $message) -Encoding UTF8
    }
}

function Show-Info([string]$message) {
    Write-Log $message
    if ($noUi) { return }
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show($message, "Eject", "OK", "Information")
}

if ($letter -eq $env:SystemDrive.TrimEnd(':')) {
    Show-Info ("Refusing to eject the system drive {0}:." -f $letter)
    exit 2
}

$ProtectedIds = @([int]$PID)
$cur = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
for ($i = 0; $i -lt 20 -and $cur -and $cur.ParentProcessId -gt 0; $i++) {
    $parentId = [int]$cur.ParentProcessId
    if ($ProtectedIds -contains $parentId) { break }
    $ProtectedIds += $parentId
    $cur = Get-CimInstance Win32_Process -Filter "ProcessId=$parentId"
}

function Test-Excluded([string]$name, [int]$processId) {
    if ($processId -le 4) { return $true }
    if ($processId -eq $PID) { return $true }
    if ($ProtectedIds -contains $processId) { return $true }
    $base = [System.IO.Path]::GetFileNameWithoutExtension($name)
    if (-not $base) { $base = $name }
    return ($ExcludeProcesses -contains $base.ToLowerInvariant())
}

$logDisk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='${letter}:'"
if (-not $logDisk) {
    Show-Info ("Drive {0}: was not found. Connect the drive and try again." -f $letter)
    exit 1
}
if (-not $logDisk.Size) {
    Show-Info ("Drive {0}: has no media. It is already safe to unplug." -f $letter)
    exit 0
}

$disk = $logDisk |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskPartition |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskDrive |
    Where-Object { $_.PNPDeviceID } |
    Select-Object -First 1
if (-not $disk) {
    Show-Info ("Could not identify the physical disk for {0}:. Nothing was ejected." -f $letter)
    exit 1
}

# Safety: refuse to touch anything that is not removable or USB-attached.
$iface = ''
$diskInfo = Get-CimInstance Win32_DiskDrive -Filter "Index=$($disk.Index)"
if ($diskInfo) { $iface = [string]$diskInfo.InterfaceType }
if ($logDisk.DriveType -ne 2 -and $iface -ne 'USB') {
    Show-Info ("Refusing: {0} is not a removable or USB drive." -f $root)
    exit 2
}

$deviceIds = @($disk.PNPDeviceID)
$curId = $disk.PNPDeviceID
for ($i = 0; $i -lt 4; $i++) {
    $parentId = (Get-PnpDeviceProperty -InstanceId $curId -KeyName 'DEVPKEY_Device_Parent' -ErrorAction SilentlyContinue).Data
    if (-not $parentId) { break }
    $deviceIds += $parentId
    $curId = $parentId
}

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class EjectorFast {
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Locate_DevNodeW(out uint dn, string id, int flags);
    [DllImport("cfgmgr32.dll")]
    static extern int CM_Get_Parent(out uint parent, uint dn, int flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Request_Device_EjectW(uint dn, out int vetoType, StringBuilder vetoName, int len, int flags);

    public static string TryEject(string pnpId) {
        uint dn, parent;
        if (CM_Locate_DevNodeW(out dn, pnpId, 0) != 0) return "Device node not found";
        if (CM_Get_Parent(out parent, dn, 0) == 0) dn = parent;
        int vType;
        var vName = new StringBuilder(512);
        int res = CM_Request_Device_EjectW(dn, out vType, vName, vName.Capacity, 0);
        if (res == 0) return "";
        string details = "Code: " + res + ", VetoType: " + vType;
        if (vName.Length > 0) details += ", Object: " + vName;
        return details;
    }
}

public static class HandleScanner {
    [StructLayout(LayoutKind.Sequential)]
    struct SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX {
        public IntPtr Object;
        public IntPtr UniqueProcessId;
        public IntPtr HandleValue;
        public uint GrantedAccess;
        public ushort CreatorBackTraceIndex;
        public ushort ObjectTypeIndex;
        public uint HandleAttributes;
        public uint Reserved;
    }

    [DllImport("ntdll.dll")]
    static extern int NtQuerySystemInformation(int infoClass, IntPtr info, int length, out int returnLength);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int processId);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DuplicateHandle(IntPtr srcProcess, IntPtr srcHandle, IntPtr dstProcess, out IntPtr dstHandle, uint access, bool inherit, uint options);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")]
    static extern uint GetFileType(IntPtr handle);
    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern uint GetFinalPathNameByHandleW(IntPtr handle, StringBuilder path, uint length, uint flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool GetVolumeNameForVolumeMountPointW(string mountPoint, StringBuilder volumeName, uint length);

    static IntPtr GetHandleBuffer(out long count, out int entrySize) {
        entrySize = Marshal.SizeOf(typeof(SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX));
        int size = 1 << 20;
        while (true) {
            IntPtr buf = Marshal.AllocHGlobal(size);
            int ret;
            int status = NtQuerySystemInformation(64, buf, size, out ret);
            if (status == 0) {
                count = Marshal.ReadIntPtr(buf).ToInt64();
                return buf;
            }
            Marshal.FreeHGlobal(buf);
            if ((uint)status == 0xC0000004u) {
                size *= 2;
                if (size > (1 << 29)) throw new Exception("Handle table too large");
                continue;
            }
            throw new Exception("NtQuerySystemInformation 0x" + status.ToString("X8"));
        }
    }

    public static int[] GetHolderPids(string driveLetter) {
        var pids = new HashSet<int>();
        string mount = driveLetter.ToUpperInvariant() + ":\\";
        string dosPrefix = "\\\\?\\" + driveLetter.ToUpperInvariant() + ":\\";
        string guidPrefix = null;
        var vol = new StringBuilder(512);
        if (GetVolumeNameForVolumeMountPointW(mount, vol, (uint)vol.Capacity)) {
            guidPrefix = vol.ToString();
        }

        string tmp = System.IO.Path.GetTempFileName();
        try {
            using (var fs = new System.IO.FileStream(tmp, System.IO.FileMode.Open, System.IO.FileAccess.ReadWrite, System.IO.FileShare.ReadWrite)) {
                IntPtr ownHandle = fs.SafeFileHandle.DangerousGetHandle();
                int myPid = System.Diagnostics.Process.GetCurrentProcess().Id;
                long count;
                int entrySize;
                IntPtr buf = GetHandleBuffer(out count, out entrySize);
                try {
                    IntPtr entries = IntPtr.Add(buf, IntPtr.Size * 2);
                    ushort fileType = 0;
                    for (long i = 0; i < count; i++) {
                        var e = (SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX)Marshal.PtrToStructure(IntPtr.Add(entries, (int)(i * entrySize)), typeof(SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX));
                        if (e.UniqueProcessId.ToInt64() == myPid && e.HandleValue == ownHandle) {
                            fileType = e.ObjectTypeIndex;
                            break;
                        }
                    }
                    if (fileType == 0) return new int[0];

                    var byPid = new Dictionary<int, List<IntPtr>>();
                    for (long i = 0; i < count; i++) {
                        var e = (SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX)Marshal.PtrToStructure(IntPtr.Add(entries, (int)(i * entrySize)), typeof(SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX));
                        if (e.ObjectTypeIndex != fileType) continue;
                        int pid = (int)e.UniqueProcessId.ToInt64();
                        if (pid <= 4 || pid == myPid) continue;
                        if (!byPid.ContainsKey(pid)) byPid[pid] = new List<IntPtr>();
                        byPid[pid].Add(e.HandleValue);
                    }

                    foreach (var pair in byPid) {
                        IntPtr hProc = OpenProcess(0x0040, false, pair.Key);
                        if (hProc == IntPtr.Zero) continue;
                        try {
                            foreach (IntPtr hv in pair.Value) {
                                IntPtr dup = IntPtr.Zero;
                                try {
                                    if (!DuplicateHandle(hProc, hv, GetCurrentProcess(), out dup, 0, false, 2)) continue;
                                    if (GetFileType(dup) != 1) continue;
                                    var sb = new StringBuilder(1024);
                                    uint n = GetFinalPathNameByHandleW(dup, sb, (uint)sb.Capacity, 0);
                                    if (n == 0 || n >= sb.Capacity) continue;
                                    string path = sb.ToString();
                                    bool match = path.StartsWith(dosPrefix, StringComparison.OrdinalIgnoreCase);
                                    if (!match && guidPrefix != null) {
                                        match = path.StartsWith(guidPrefix, StringComparison.OrdinalIgnoreCase);
                                    }
                                    if (match) {
                                        pids.Add(pair.Key);
                                        break;
                                    }
                                } finally {
                                    if (dup != IntPtr.Zero) CloseHandle(dup);
                                }
                            }
                        } finally {
                            CloseHandle(hProc);
                        }
                    }
                } finally {
                    Marshal.FreeHGlobal(buf);
                }
            }
        } finally {
            try { System.IO.File.Delete(tmp); } catch {}
        }
        var result = new int[pids.Count];
        pids.CopyTo(result);
        return result;
    }
}

public static class VolumeFlush {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(Microsoft.Win32.SafeHandles.SafeFileHandle handle, uint code, IntPtr inBuffer, uint inSize, IntPtr outBuffer, uint outSize, out uint bytesReturned, IntPtr overlapped);

    public static string FlushAndEject(string driveLetter) {
        string path = "\\\\.\\" + driveLetter.ToUpperInvariant() + ":";
        using (var h = CreateFileW(path, 0xC0000000, 0x3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
            if (h.IsInvalid) return "open failed: " + Marshal.GetLastWin32Error();
            uint bytes;
            bool locked = DeviceIoControl(h, 0x00090018, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytes, IntPtr.Zero);
            if (!locked) return "volume is still in use (lock failed: " + Marshal.GetLastWin32Error() + ")";
            bool dismounted = DeviceIoControl(h, 0x00090020, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytes, IntPtr.Zero);
            IntPtr allow = Marshal.AllocHGlobal(1);
            Marshal.WriteByte(allow, 0, 0);
            bool allowed = DeviceIoControl(h, 0x002D4804, allow, 1, IntPtr.Zero, 0, out bytes, IntPtr.Zero);
            Marshal.FreeHGlobal(allow);
            bool ejected = DeviceIoControl(h, 0x002D4808, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytes, IntPtr.Zero);
            DeviceIoControl(h, 0x0009001C, IntPtr.Zero, 0, IntPtr.Zero, 0, out bytes, IntPtr.Zero);
            if (!dismounted) return "dismount failed: " + Marshal.GetLastWin32Error();
            if (!ejected) return "media eject failed: " + Marshal.GetLastWin32Error();
            return "ok";
        }
    }
}
"@

function Get-DriveProcesses {
    $escapedRoot = [regex]::Escape($root)
    Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -gt 4 -and
        -not (Test-Excluded $_.Name ([int]$_.ProcessId)) -and
        (
            ($_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) -or
            ($_.CommandLine -and [regex]::IsMatch($_.CommandLine, $escapedRoot, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase))
        )
    } | ForEach-Object {
        [pscustomobject]@{ Id = [int]$_.ProcessId; Name = $_.Name; Path = $_.ExecutablePath }
    }
}

function Get-ModuleProcesses {
    Get-Process | ForEach-Object {
        $proc = $_
        try {
            foreach ($m in $proc.Modules) {
                if ($m.FileName -and $m.FileName.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
                    [pscustomobject]@{ Id = $proc.Id; Name = $proc.ProcessName; Path = $proc.Path }
                    break
                }
            }
        } catch {}
    }
}

function Get-HandleProcesses {
    foreach ($id in [HandleScanner]::GetHolderPids($letter)) {
        $p = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($p) {
            [pscustomobject]@{ Id = $id; Name = $p.ProcessName; Path = $p.Path }
        }
    }
}

function Get-EventBlockers([datetime]$since) {
    if (-not $disk.PNPDeviceID) { return }
    $events = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 225; StartTime = $since } -MaxEvents 50
    foreach ($evt in @($events)) {
        try { $xml = [xml]$evt.ToXml() } catch { continue }
        $data = @{}
        foreach ($n in $xml.Event.EventData.Data) { $data[$n.Name] = [string]$n.'#text' }
        if ($data['DeviceInstance'] -and ($deviceIds -notcontains $data['DeviceInstance'])) { continue }
        $procId = 0
        [void][int]::TryParse($data['ProcessId'], [ref]$procId)
        if ($procId -le 4 -or $procId -eq $PID) { continue }
        $procName = [System.IO.Path]::GetFileName($data['ProcessName'])
        if (-not $procName) { $procName = 'unknown' }
        if (Test-Excluded $procName $procId) { continue }
        [pscustomobject]@{ Id = $procId; Name = $procName; Path = $data['ProcessName'] }
    }
}

function Close-ExplorerWindows {
    try {
        $shell = New-Object -ComObject Shell.Application
        foreach ($w in @($shell.Windows())) {
            try {
                $path = $w.Document.Folder.Self.Path
                if ($path -and $path.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $w.Quit()
                }
            } catch {}
        }
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    } catch {}
}

function Stop-Blockers($items) {
    foreach ($item in $items) {
        $p = Get-Process -Id $item.Id -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        try {
            if ($p.MainWindowHandle -ne 0) { [void]$p.CloseMainWindow() }
        } catch {}
    }
    Start-Sleep -Milliseconds $KillWaitMs
    $stopped = @()
    $failed = @()
    foreach ($item in $items) {
        $p = Get-Process -Id $item.Id -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        try {
            Stop-Process -Id $item.Id -Force -ErrorAction Stop
            $stopped += $item
        } catch {
            $failed += ("{0} (PID {1})" -f $item.Name, $item.Id)
        }
    }
    Start-Sleep -Milliseconds 500
    return @{ Stopped = $stopped; Failed = $failed }
}

function Get-VetoHint([string]$detail) {
    if ($detail -match 'VetoType:\s*(\d+)') {
        switch ([int]$matches[1]) {
            1 { return "A legacy device is blocking removal." }
            2 { return "The device is disabled." }
            3 { return "A driver is waiting for a close operation." }
            4 { return "A device query veto was issued." }
            5 { return "A Windows service is blocking removal. This may require waiting or administrator rights." }
            6 { return "A file is still open on the drive." }
            7 { return "The device itself is blocking removal." }
            8 { return "A driver is blocking removal." }
            9 { return "The device reported an illegal request." }
            default { return "The device is in use." }
        }
    }
    return ""
}

function Invoke-ElevatedRetry {
    $self = $env:EJECT_SELF
    if (-not $self -or -not (Test-Path -LiteralPath $self)) {
        Write-Log "Cannot request administrator rights: script path is unknown."
        return $false
    }
    $hash = (Get-FileHash -LiteralPath $self -Algorithm SHA256).Hash
    $escaped = $self.Replace("'", "''")
    $command = "`$env:EJECT_ELEVATION_TRIED='1'; `$h=(Get-FileHash -LiteralPath '$escaped' -Algorithm SHA256).Hash; if (`$h -ne '$hash') { exit 9 }; & ([scriptblock]::Create((Get-Content -LiteralPath '$escaped' -Raw -Encoding UTF8))) '${letter}:'"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    try {
        Write-Log "Requesting administrator rights..."
        $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded) -Wait -PassThru -ErrorAction Stop
        if ($p) {
            Write-Log ("Elevated attempt exit code: {0}" -f $p.ExitCode)
            return ($p.ExitCode -eq 0)
        }
    } catch {
        Write-Log ("Administrator request cancelled or failed: {0}" -f $_.Exception.Message)
    }
    return $false
}

function Show-Failure([string]$detail, $failed) {
    $hint = Get-VetoHint $detail
    $text = "Could not safely eject drive ${letter}:.`n`n$detail"
    if ($hint) { $text += "`n$hint" }
    if ($failed -and $failed.Count -gt 0) {
        $text += "`n`nCould not close:`n" + (($failed | Select-Object -Unique) -join "`n")
    }
    $text += "`n`nClose the programs that use this drive and try again."
    $silentElevated = ($env:EJECT_ELEVATION_TRIED -eq '1' -and $isAdmin)
    if ($noUi -or $silentElevated) {
        Write-Log $text
    } else {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($text, "Ejection error", "OK", "Warning")
    }
}

if ($dryRun) {
    Write-Log "DRY RUN: no eject, no processes will be closed."
    Write-Log ("Drive: {0} ({1})" -f $root, $disk.PNPDeviceID)
    $known = @()
    $known += @(Get-DriveProcesses)
    $known += @(Get-EventBlockers (Get-Date).AddMinutes(-30))
    $known += @(Get-HandleProcesses)
    $known += @(Get-ModuleProcesses)
    $known = @($known | Where-Object { $_ } | Sort-Object Id -Unique)
    if ($known.Count -gt 0) {
        Write-Log "Processes that may hold the drive:"
        foreach ($p in $known) { Write-Log ("  {0} (PID {1})" -f $p.Name, $p.Id) }
    } else {
        Write-Log "No blocking user processes detected."
    }
    exit 0
}

$lastError = ''
$failed = @()
$triedExplorer = $false

for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    if (-not $triedExplorer) {
        Close-ExplorerWindows
        $triedExplorer = $true
        Start-Sleep -Milliseconds 300
    }

    Write-Log ("Attempt {0}/{1}: ejecting {2}" -f $attempt, $MaxAttempts, $root)
    $started = Get-Date
    $err = [EjectorFast]::TryEject($disk.PNPDeviceID)
    if ($err -eq "") { Show-Info ("Drive {0}: was ejected. You can safely unplug it." -f $letter); exit 0 }
    $lastError = $err
    Write-Log ("  Veto: {0}" -f $err)

    Start-Sleep -Milliseconds 400

    $candidates = @()
    $candidates += @(Get-EventBlockers $started.AddSeconds(-1))
    if ($attempt -eq 1) {
        $candidates += @(Get-DriveProcesses)
        $candidates += @(Get-HandleProcesses)
        $candidates += @(Get-ModuleProcesses)
    }

    $unique = @{}
    foreach ($c in $candidates) {
        if (-not $c) { continue }
        if (-not $unique.ContainsKey($c.Id)) { $unique[$c.Id] = $c }
    }
    $targets = @($unique.Values | Where-Object { -not (Test-Excluded $_.Name $_.Id) })

    if ($targets.Count -eq 0) {
        Write-Log "  No closeable user process reported."
        break
    }

    foreach ($t in $targets) { Write-Log ("  Closing: {0} (PID {1})" -f $t.Name, $t.Id) }
    $result = Stop-Blockers $targets
    if ($result.Failed.Count -gt 0) { $failed += $result.Failed }
    if ($result.Stopped.Count -eq 0 -and $result.Failed.Count -gt 0) { break }
    Start-Sleep -Milliseconds 900
}

# If the normal ejection was refused, ask for administrator rights and retry once.
if (-not $isAdmin -and -not $noUi -and $env:EJECT_NO_ELEVATE -ne '1' -and $env:EJECT_ELEVATION_TRIED -ne '1') {
    Write-Log "Standard ejection failed. Requesting administrator rights..."
    if (Invoke-ElevatedRetry) { exit 0 }
    Write-Log "Continuing without administrator rights."
}

# Last resort without administrator rights:
# lock + dismount + flush the volume, then eject the media through the storage driver.
Close-ExplorerWindows
Start-Sleep -Milliseconds 500
$flush = [VolumeFlush]::FlushAndEject($letter)
Write-Log ("  Volume flush: {0}" -f $flush)
if ($flush -eq "ok") {
    $err = [EjectorFast]::TryEject($disk.PNPDeviceID)
    if ($err -eq "") {
        Show-Info ("Drive {0}: was ejected. You can safely unplug it." -f $letter)
        exit 0
    }
    Show-Info ("Drive {0}: was flushed and the media was ejected. You can safely unplug it." -f $letter)
    exit 0
}

$err = [EjectorFast]::TryEject($disk.PNPDeviceID)
if ($err -eq "") { Show-Info ("Drive {0}: was ejected. You can safely unplug it." -f $letter); exit 0 }
if ($err) { $lastError = $err }
Show-Failure $lastError $failed
exit 1
