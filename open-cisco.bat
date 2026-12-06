@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion

set "PATH_DIR=%~dp0"
if "%PATH_DIR:~-1%"=="\" set "PATH_DIR=%PATH_DIR:~0,-1%"
set "PATH_FILE=%PATH_DIR%\cisco_path.txt"
set "PT_EXE="

rem Proxy used for logging in (change the port here if needed)
set "PT_PROXY_SERVER=127.0.0.1:9999"
rem How many seconds to wait for the login window to show up
set "PT_DETECT_TIMEOUT=300"

rem 1. Read all saved paths from cisco_path.txt and check them one by one
if exist "%PATH_FILE%" (
    for /f "usebackq delims=" %%L in ("%PATH_FILE%") do (
        if not defined PT_EXE (
            set "CHECK_PATH=%%~L"
            if exist "!CHECK_PATH!" (
                set "PT_EXE=!CHECK_PATH!"
            )
        )
    )
)

rem 2. If no working path is found - search the standard folders in Program Files
if not defined PT_EXE (
    set "COUNT=0"
    for /d %%D in ("C:\Program Files\Cisco Packet Tracer*" "C:\Program Files (x86)\Cisco Packet Tracer*") do (
        if exist "%%~D\bin\PacketTracer.exe" (
            set /a COUNT+=1
            set "FOUND_!COUNT!=%%~D\bin\PacketTracer.exe"
            set "NAME_!COUNT!=%%~nxD"
        )
    )

    if !COUNT! equ 1 (
        set "PT_EXE=!FOUND_1!"
    )

    if !COUNT! gtr 1 (
        echo Found multiple installations:
        echo.
        for /l %%i in (1,1,!COUNT!) do (
            echo   [%%i] !NAME_%%i!
        )
        echo   [0] Select folder manually...
        echo.
        set /p "CHOICE=Enter number: "
        
        if "!CHOICE!"=="0" (
            set "PT_EXE="
        ) else (
            for /l %%i in (1,1,!COUNT!) do (
                if "!CHOICE!"=="%%i" set "PT_EXE=!FOUND_%%i!"
            )
        )
    )
)

rem 3. Select the folder manually (both the Cisco Packet Tracer root and the bin folder itself work)
if not defined PT_EXE (
    set "SELECTED_DIR="
    for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "Add-Type -AssemblyName System.Windows.Forms; $f = New-Object System.Windows.Forms.FolderBrowserDialog; if ($f.ShowDialog() -eq 'OK') { $f.SelectedPath }"`) do (
        set "SELECTED_DIR=%%i"
    )

    if defined SELECTED_DIR (
        if "!SELECTED_DIR:~-1!"=="\" set "SELECTED_DIR=!SELECTED_DIR:~0,-1!"
        
        if exist "!SELECTED_DIR!\bin\PacketTracer.exe" (
            set "PT_EXE=!SELECTED_DIR!\bin\PacketTracer.exe"
        ) else if exist "!SELECTED_DIR!\PacketTracer.exe" (
            set "PT_EXE=!SELECTED_DIR!\PacketTracer.exe"
        )
    )
)

rem 4. Append the newly found path to cisco_path.txt (without duplicates)
if defined PT_EXE (
    set "CLEAN_PATH=!PT_EXE:"=!"
    set "ALREADY_SAVED=0"
    
    if exist "%PATH_FILE%" (
        for /f "usebackq delims=" %%L in ("%PATH_FILE%") do (
            if /i "%%~L"=="!CLEAN_PATH!" set "ALREADY_SAVED=1"
        )
    )
    
    if "!ALREADY_SAVED!"=="0" (
        >>"%PATH_FILE%" echo !CLEAN_PATH!
    )
) else (
    echo PacketTracer.exe not found.
    goto :wait_and_exit
)

rem 5. Turn the temporary proxy on, start Packet Tracer and keep the proxy enabled
rem    only while the "Cisco Packet Tracer Login" window exists.
rem    The previous proxy settings are saved and restored automatically.
set "PT_TARGET=!PT_EXE!"
set "PS_SELF=%~f0"

powershell -NoProfile -ExecutionPolicy Bypass -Command "$t = [IO.File]::ReadAllText($env:PS_SELF); $b = [string]::Concat('__PS', '_START__'); $e = [string]::Concat('__PS', '_END__'); $s = $t.Substring($t.IndexOf($b) + $b.Length); $s = $s.Substring(0, $s.IndexOf($e)); Invoke-Expression $s"

echo.
goto :wait_and_exit

rem Wait 5 seconds, then let the window close on its own
:wait_and_exit
echo Window will close in 5 seconds...
ping -n 6 127.0.0.1 >nul
exit /b


__PS_START__
# ---------------------------------------------------------------------------
# This block is executed by the batch part above. Do not move the markers.
# ---------------------------------------------------------------------------
$ErrorActionPreference = 'Stop'

$reg = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$exe = $env:PT_TARGET
$proxyServer = $env:PT_PROXY_SERVER
$detectTimeout = 300
if ($env:PT_DETECT_TIMEOUT) { $detectTimeout = [int]$env:PT_DETECT_TIMEOUT }
if (-not $proxyServer) { $proxyServer = '127.0.0.1:9999' }

# Cyrillic "Vhod" (login) built from char codes, so the file stays pure ASCII
$vhod = [string]([char]0x0412 + [char]0x0445 + [char]0x043E + [char]0x0434)

# --- list the titles of all top-level windows that belong to the given processes
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class PtWin
{
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumProc callback, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int maxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowTextLengthW(IntPtr hWnd);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    public static List<string> Titles(uint[] pids)
    {
        var wanted = new HashSet<uint>(pids);
        var titles = new List<string>();
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
        {
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if (wanted.Contains(pid))
            {
                int len = GetWindowTextLengthW(hWnd);
                if (len > 0)
                {
                    var sb = new StringBuilder(len + 2);
                    GetWindowTextW(hWnd, sb, sb.Capacity);
                    titles.Add(sb.ToString());
                }
            }
            return true;
        }, IntPtr.Zero);
        return titles;
    }
}
'@

# --- tell WinINet that the registry proxy settings changed
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class PtInet
{
    [DllImport("wininet.dll", SetLastError = true)]
    public static extern bool InternetSetOption(IntPtr hInternet, int option, IntPtr buffer, int bufferLength);
}
'@

function Sync-Proxy {
    # 39 = INTERNET_OPTION_SETTINGS_CHANGED, 37 = INTERNET_OPTION_REFRESH
    [void][PtInet]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
    [void][PtInet]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
}

function Test-LoginWindow([string]$title) {
    return ($title -match 'Packet Tracer') -and ($title -match ('(?i)(Login|Log In|Sign In|Sign On|' + $vhod + ')'))
}

function Get-PtTitles {
    $ids = @(Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessName -like '*PacketTracer*' } |
        ForEach-Object { [uint32]$_.Id })
    if ($ids.Count -eq 0) { return @() }
    return @([PtWin]::Titles([uint32[]]$ids))
}

function Test-PtRunning {
    $p = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like '*PacketTracer*' })
    return ($p.Count -gt 0)
}

# --- remember the current proxy settings so they can be restored exactly
$prevEnable = 0
$prevServer = ''
$hadServer = $false
$current = Get-ItemProperty -Path $reg -ErrorAction SilentlyContinue
if ($null -ne $current) {
    if ($null -ne $current.ProxyEnable) { $prevEnable = [int]$current.ProxyEnable }
    if ($null -ne $current.ProxyServer) {
        $prevServer = [string]$current.ProxyServer
        $hadServer = $true
    }
}

$seen = $false
try {
    New-ItemProperty -Path $reg -Name ProxyEnable -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $reg -Name ProxyServer -Value $proxyServer -PropertyType String -Force | Out-Null
    Sync-Proxy
    Write-Host ('[proxy] Temporary proxy turned on: ' + $proxyServer)

    Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) | Out-Null
    Write-Host ('[proxy] Waiting for the login window (up to ' + $detectTimeout + ' s)...')

    # phase 1: wait for the "Cisco Packet Tracer Login" window to appear
    $deadline = (Get-Date).AddSeconds($detectTimeout)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-PtRunning)) { break }
        $titles = @(Get-PtTitles)
        if (@($titles | Where-Object { Test-LoginWindow $_ }).Count -gt 0) {
            $seen = $true
            break
        }
        Start-Sleep -Milliseconds 250
    }

    if ($seen) {
        # phase 2: keep the proxy on until the login window is gone.
        # A 2 second grace period avoids reacting to a title flicker.
        Write-Host '[proxy] Login window found. The proxy stays on until it disappears...'
        $goneAt = $null
        while ($true) {
            if (-not (Test-PtRunning)) { break }
            $titles = @(Get-PtTitles)
            if (@($titles | Where-Object { Test-LoginWindow $_ }).Count -gt 0) {
                $goneAt = $null
            } elseif ($null -eq $goneAt) {
                $goneAt = Get-Date
            } elseif (((Get-Date) - $goneAt).TotalSeconds -ge 2) {
                break
            }
            Start-Sleep -Milliseconds 250
        }
        Write-Host '[proxy] Login window is gone.'
    } else {
        Write-Host '[proxy] Login window was not detected in time.'
    }
} finally {
    Write-Host '[proxy] Restoring the previous proxy settings...'
    New-ItemProperty -Path $reg -Name ProxyEnable -Value $prevEnable -PropertyType DWord -Force | Out-Null
    if ($hadServer) {
        New-ItemProperty -Path $reg -Name ProxyServer -Value $prevServer -PropertyType String -Force | Out-Null
    } else {
        Remove-ItemProperty -Path $reg -Name ProxyServer -ErrorAction SilentlyContinue
    }
    Sync-Proxy
    Write-Host '[proxy] Done.'
}
__PS_END__
