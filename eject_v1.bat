<# : batch
@echo off
chcp 65001 >nul
if /I "%~dp0"=="%TEMP%\" goto :MAIN
set "W=%TEMP%\ej_%RANDOM%.bat"
copy /Y "%~f0" "%W%" >nul && start "" /D "%TEMP%" /min cmd /c ""%W%" %~d0"
exit /b

:MAIN
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -LiteralPath '%~f0' -Raw -Encoding UTF8))) '%~1'"
del /f /q "%~f0" >nul 2>&1
exit /b
#>

param([string]$Drive)
$ErrorActionPreference = 'SilentlyContinue'

# --- Конфигурация ---
$ExcludeProcesses = @('explorer', 'winlogon', 'csrss', 'services', 'lsass', 'svchost', 'dwm', 'System')
$GracefulCloseWaitMs = 700
$ForceCloseWaitMs = 400
# --------------------

if ($Drive -notmatch '^([A-Za-z])') { exit 1 }
$letter = $matches.ToUpper()
$root = "${letter}:\"

$logDisk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='${letter}:'"
if (-not $logDisk) { exit 0 }

# Находим физический диск и проверяем, что он съёмный (DriveType=2) или подключён по USB
$disk = $logDisk |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskPartition |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskDrive |
    Where-Object { $_.PNPDeviceID -and ($logDisk.DriveType -eq 2 -or $_.InterfaceType -eq 'USB') } |
    Select-Object -First 1

if (-not $disk) { exit 0 }

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;

public class Ejector {
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Locate_DevNodeW(out uint dn, string id, int flags);
    [DllImport("cfgmgr32.dll")]
    static extern int CM_Get_Parent(out uint parent, uint dn, int flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Request_Device_EjectW(uint dn, out int vetoType, StringBuilder vetoName, int len, int flags);

    public static string TryEject(string pnpId) {
        uint dn, parent;
        if (CM_Locate_DevNodeW(out dn, pnpId, 0) != 0) return "Устройство не найдено";
        if (CM_Get_Parent(out parent, dn, 0) == 0) dn = parent;
        int vType;
        var vName = new StringBuilder(256);
        int res = CM_Request_Device_EjectW(dn, out vType, vName, vName.Capacity, 0);
        return res == 0 ? "" : "Код: " + res + (vName.Length > 0 ? " (" + vName + ")" : "");
    }
}
"@

# 1. Штатная попытка извлечения
if ([Ejector]::TryEject($disk.PNPDeviceID) -eq "") { exit 0 }

# 2. Поиск и закрытие процессов, удерживающих диск
$procs = Get-CimInstance Win32_Process | Where-Object {
    $_.ProcessId -gt 4 -and $_.ProcessId -ne $PID -and
    ($ExcludeProcesses -notcontains ($_.Name -replace '\.exe$','')) -and (
        ($_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) -or
        ($_.CommandLine -and $_.CommandLine.IndexOf($root, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    )
}

foreach ($p in $procs) {
    $procObj = Get-Process -Id $p.ProcessId
    if ($procObj.MainWindowHandle -ne [IntPtr]::Zero) { [void]$procObj.CloseMainWindow() }
}
Start-Sleep -Milliseconds $GracefulCloseWaitMs

foreach ($p in $procs) { Stop-Process -Id $p.ProcessId -Force }
Start-Sleep -Milliseconds $ForceCloseWaitMs

# 3. Повторная попытка после закрытия процессов
$err = [Ejector]::TryEject($disk.PNPDeviceID)
if ($err -eq "") { exit 0 }

# 4. Уведомление, если устройство всё ещё заблокировано
Add-Type -AssemblyName System.Windows.Forms
[void][System.Windows.Forms.MessageBox]::Show("Не удалось безопасно извлечь диск ${letter}:`n$err", "Ошибка извлечения", "OK", "Warning")
exit 1
