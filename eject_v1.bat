<# : batch
@echo off
chcp 65001 >nul
if /I "%~dp0"=="%TEMP%\" goto :MAIN
set "W=%TEMP%\ej_%RANDOM%.bat"
copy /Y "%~f0" "%W%" >nul 2>&1 || exit /b 1
start "" /D "%TEMP%" /min cmd /c ""%W%" "%~d0""
exit /b

:MAIN
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -LiteralPath '%~f0' -Raw -Encoding UTF8))) '%~1'"
set "RC=%errorlevel%"
del /f /q "%~f0" >nul 2>&1
exit /b %RC%
#>

param([string]$Drive)
$ErrorActionPreference = 'SilentlyContinue'

# --- Configuration ---
$ExcludeProcesses = @('explorer', 'winlogon', 'csrss', 'services', 'lsass', 'svchost', 'dwm', 'System')
$PostKillWaitMs = 200
# --------------------

if ($Drive -notmatch '^([A-Za-z])') { exit 1 }
$letter = $matches[1].ToUpper()
$root = "${letter}:\"

$logDisk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='${letter}:'"
if (-not $logDisk) { exit 0 }

$disk = $logDisk |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskPartition |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskDrive |
    Where-Object { $_.PNPDeviceID } |
    Select-Object -First 1

if (-not $disk) { exit 1 }

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;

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
        var vName = new StringBuilder(256);
        int res = CM_Request_Device_EjectW(dn, out vType, vName, vName.Capacity, 0);
        if (res == 0) return "";
        string details = "Code: " + res + ", VetoType: " + vType;
        if (vName.Length > 0) details += ", Object: " + vName;
        return details;
    }
}
"@

# 1. Immediate normal attempt
$err = [EjectorFast]::TryEject($disk.PNPDeviceID)
if ($err -eq "") { exit 0 }

# 2. Quickly terminate processes running from the disk (except exclusions)
$killed = $false
Get-CimInstance Win32_Process | Where-Object {
    $_.ProcessId -gt 4 -and $_.ProcessId -ne $PID -and
    ($ExcludeProcesses -notcontains ($_.Name -replace '\.exe$', '')) -and
    $_.ExecutablePath -and
    $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)
} | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force
    $killed = $true
}

# 3. Retry only if some process was actually closed
if ($killed) {
    Start-Sleep -Milliseconds $PostKillWaitMs
    $err = [EjectorFast]::TryEject($disk.PNPDeviceID)
    if ($err -eq "") { exit 0 }
}

# 4. Error reason dialog (stays open until "OK" is pressed)
Add-Type -AssemblyName System.Windows.Forms
[void][System.Windows.Forms.MessageBox]::Show(
    "Failed to safely eject disk ${letter}:`n$err",
    "Ejection error",
    "OK",
    "Warning"
)
exit 1
