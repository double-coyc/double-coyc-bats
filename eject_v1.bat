<# : batch
@echo off
chcp 65001 >nul
setlocal EnableExtensions

:: Копируем в %TEMP%, чтобы освободить дескрипторы на целевом диске
if /I "%~dp0"=="%TEMP%\" goto :MAIN
set "WORKER=%TEMP%\eject_v1_%RANDOM%.bat"
copy /Y "%~f0" "%WORKER%" >nul 2>&1
if not exist "%WORKER%" exit /b 1
start "" /D "%TEMP%" /min cmd /c ""%WORKER%" "%~d0""
exit /b

:MAIN
set "TARGET_DRIVE=%~1"
if "%TARGET_DRIVE%"=="" set "TARGET_DRIVE=%~d0"

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "& ([scriptblock]::Create((Get-Content -LiteralPath '%~f0' -Raw -Encoding UTF8))) '%TARGET_DRIVE%'"
set "RC=%errorlevel%"

del /f /q "%~f0" >nul 2>&1
exit /b %RC%
#>

param([string]$DriveLetter)

$ErrorActionPreference = 'SilentlyContinue'

if ([string]::IsNullOrWhiteSpace($DriveLetter)) { exit 1 }
$m = [regex]::Match($DriveLetter.Trim(), '^([A-Za-z])')
if (-not $m.Success) { exit 1 }

$letter = $m.Groups[1].Value.ToUpper()
$driveRoot = "${letter}:\"

$logDisk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='${letter}:'"
if (-not $logDisk) { exit 0 }

$disk = $logDisk |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskPartition |
    Get-CimAssociatedInstance -ResultClassName Win32_DiskDrive |
    Where-Object { $_.PNPDeviceID } |
    Select-Object -First 1

if (-not $disk) { exit 1 }
$pnpId = [string]$disk.PNPDeviceID

$csharp = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class EjectV1 {
    private const int RM_RESULT_MORE_DATA = 234;
    private const uint WM_CLOSE = 0x0010;

    private const uint GENERIC_READ = 0x80000000;
    private const uint GENERIC_WRITE = 0x40000000;
    private const uint FILE_SHARE_READ = 0x00000001;
    private const uint FILE_SHARE_WRITE = 0x00000002;
    private const uint OPEN_EXISTING = 3;
    private const uint FSCTL_LOCK_VOLUME = 0x00090018;
    private const uint FSCTL_DISMOUNT_VOLUME = 0x00090020;

    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    private static extern int CM_Locate_DevNodeW(out uint pdnDevInst, string pDeviceID, int ulFlags);

    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    private static extern int CM_Get_Parent(out uint pdnDevInst, uint dnDevInst, int ulFlags);

    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    private static extern int CM_Request_Device_EjectW(
        uint dnDevInst,
        out int pVetoType,
        StringBuilder pszVetoName,
        int ulNameLength,
        int ulFlags
    );

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    private static extern int RmStartSession(out uint pSessionHandle, int dwSessionFlags, string strSessionKey);

    [DllImport("rstrtmgr.dll")]
    private static extern int RmEndSession(uint pSessionHandle);

    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
    private static extern int RmRegisterResources(
        uint pSessionHandle,
        uint nFiles,
        string[] rgsFilenames,
        uint nApplications,
        IntPtr rgApplications,
        uint nServices,
        string[] rgsServiceNames
    );

    [DllImport("rstrtmgr.dll")]
    private static extern int RmGetList(
        uint dwSessionHandle,
        out uint pnProcInfoNeeded,
        ref uint pnProcInfo,
        [In, Out] RM_PROCESS_INFO[] rgAffectedApps,
        ref uint lpdwRebootReasons
    );

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern IntPtr PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateFileW(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        IntPtr lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        IntPtr hTemplateFile
    );

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DeviceIoControl(
        IntPtr hDevice,
        uint dwIoControlCode,
        IntPtr lpInBuffer,
        uint nInBufferSize,
        IntPtr lpOutBuffer,
        uint nOutBufferSize,
        out uint lpBytesReturned,
        IntPtr lpOverlapped
    );

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FlushFileBuffers(IntPtr hFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [StructLayout(LayoutKind.Sequential)]
    private struct RM_UNIQUE_PROCESS {
        public int dwProcessId;
        public System.Runtime.InteropServices.ComTypes.FILETIME ProcessStartTime;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct RM_PROCESS_INFO {
        public RM_UNIQUE_PROCESS Process;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string strAppName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string strServiceShortName;
        public int ApplicationType;
        public uint AppStatus;
        public uint TSSessionId;
        [MarshalAs(UnmanagedType.Bool)]
        public bool bRestartable;
    }

    public static bool TryEject(string pnpId) {
        if (string.IsNullOrEmpty(pnpId)) return false;

        uint devInst;
        if (CM_Locate_DevNodeW(out devInst, pnpId, 0) != 0) return false;

        uint parentInst;
        if (CM_Get_Parent(out parentInst, devInst, 0) == 0) {
            devInst = parentInst;
        }

        int vetoType;
        StringBuilder vetoName = new StringBuilder(256);
        return CM_Request_Device_EjectW(devInst, out vetoType, vetoName, vetoName.Capacity, 0) == 0;
    }

    public static int[] GetLockingPids(string[] filePaths) {
        List<int> pids = new List<int>();
        if (filePaths == null || filePaths.Length == 0) return pids.ToArray();

        uint handle;
        string sessionKey = Guid.NewGuid().ToString("N");
        if (RmStartSession(out handle, 0, sessionKey) != 0) return pids.ToArray();

        try {
            if (RmRegisterResources(handle, (uint)filePaths.Length, filePaths, 0, IntPtr.Zero, 0, null) == 0) {
                uint needed = 0, count = 0, reasons = 0;
                int res = RmGetList(handle, out needed, ref count, null, ref reasons);
                if (res == RM_RESULT_MORE_DATA && needed > 0) {
                    RM_PROCESS_INFO[] info = new RM_PROCESS_INFO[needed];
                    count = needed;
                    if (RmGetList(handle, out needed, ref count, info, ref reasons) == 0) {
                        for (int i = 0; i < count; i++) {
                            pids.Add(info[i].Process.dwProcessId);
                        }
                    }
                }
            }
        }
        finally {
            RmEndSession(handle);
        }

        return pids.ToArray();
    }

    public static bool LockAndDismountVolume(string volumeDevicePath) {
        IntPtr hVol = CreateFileW(
            volumeDevicePath,
            GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            IntPtr.Zero,
            OPEN_EXISTING,
            0,
            IntPtr.Zero
        );
        if (hVol == new IntPtr(-1) || hVol == IntPtr.Zero) return false;

        try {
            FlushFileBuffers(hVol);
            uint br;
            DeviceIoControl(hVol, FSCTL_LOCK_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out br, IntPtr.Zero);
            return DeviceIoControl(hVol, FSCTL_DISMOUNT_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out br, IntPtr.Zero);
        }
        finally {
            CloseHandle(hVol);
        }
    }

    public static void AutoCloseWindow(string title, int delayMs) {
        IntPtr hwnd = IntPtr.Zero;
        for (int i = 0; i < 50; i++) {
            Thread.Sleep(100);
            hwnd = FindWindow(null, title);
            if (hwnd != IntPtr.Zero) break;
        }
        if (hwnd != IntPtr.Zero) {
            Thread.Sleep(delayMs);
            PostMessage(hwnd, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
        }
    }
}
"@

Add-Type -TypeDefinition $csharp

# 1. Штатное извлечение (проводник никогда не трогаем)
if ([EjectV1]::TryEject($pnpId)) { exit 0 }

# 2. Собираем держателей (explorer и системные процессы исключены)
$neverTouch = @('explorer', 'winlogon', 'csrss', 'services', 'lsass', 'svchost', 'dwm', 'System')
$targetPids = New-Object 'System.Collections.Generic.HashSet[int]'

$files = Get-ChildItem -LiteralPath $driveRoot -Recurse -File |
    Select-Object -First 800 -ExpandProperty FullName

if ($files -and $files.Count -gt 0) {
    foreach ($p in [EjectV1]::GetLockingPids(@($files))) {
        [void]$targetPids.Add([int]$p)
    }
}

Get-CimInstance Win32_Process | Where-Object {
    $_.Name -ne 'explorer.exe' -and
    $_.ExecutablePath -and
    $_.ExecutablePath.StartsWith($driveRoot, [System.StringComparison]::OrdinalIgnoreCase)
} | ForEach-Object {
    [void]$targetPids.Add([int]$_.ProcessId)
}

# 3. Мягко закрываем окна, затем при необходимости завершаем оставшиеся процессы
foreach ($procId in @($targetPids)) {
    if ($procId -le 4 -or $procId -eq $PID) { continue }
    $proc = Get-Process -Id $procId
    if (-not $proc) { continue }
    if ($neverTouch -contains $proc.ProcessName) { continue }

    if ($proc.MainWindowHandle -ne [IntPtr]::Zero) {
        [void]$proc.CloseMainWindow()
    }
}

Start-Sleep -Milliseconds 800

foreach ($procId in @($targetPids)) {
    if ($procId -le 4 -or $procId -eq $PID) { continue }
    $proc = Get-Process -Id $procId
    if (-not $proc) { continue }
    if ($neverTouch -contains $proc.ProcessName) { continue }

    if (-not $proc.HasExited) {
        Stop-Process -Id $procId -Force
    }
}

Start-Sleep -Milliseconds 500

# 4. Повторное извлечение, затем размонтирование тома и ещё одна попытка
if ([EjectV1]::TryEject($pnpId)) { exit 0 }

[void][EjectV1]::LockAndDismountVolume("\\.\${letter}:")
Start-Sleep -Milliseconds 300

if ([EjectV1]::TryEject($pnpId)) { exit 0 }

# 5. Уведомление об ошибке с автозакрытием через 10 секунд
Add-Type -AssemblyName PresentationFramework
$title = "Безопасное извлечение"
$msg = "Не удалось извлечь диск ${letter}:`n`nВозможно, файл удерживается системной службой или программой от имени администратора."

$ps = [PowerShell]::Create()
[void]$ps.AddScript({
    param($mText, $mTitle)
    Add-Type -AssemblyName PresentationFramework
    [System.Windows.MessageBox]::Show($mText, $mTitle, "OK", "Warning") | Out-Null
}).AddArgument($msg).AddArgument($title)

$async = $ps.BeginInvoke()
[EjectV1]::AutoCloseWindow($title, 10000)

try { $ps.EndInvoke($async) } catch {}
$ps.Dispose()

exit 1
