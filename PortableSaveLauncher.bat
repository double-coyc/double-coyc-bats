@echo off
setlocal EnableDelayedExpansion

set "ScriptDir=%~dp0"
set "ScriptDir=%ScriptDir:~0,-1%"
set "ConfigFile=%ScriptDir%\config.ini"

if /i "%~1"=="--setup" goto :Setup
if not exist "%ConfigFile%" goto :Setup

for /f "usebackq tokens=1,* delims==" %%A in ("%ConfigFile%") do (
    if /i "%%A"=="GameExe" set "AppPath=%%B"
    if /i "%%A"=="SystemSaveDir" set "DestDir=%%B"
    if /i "%%A"=="PortableSaveDir" set "SourceDir=%%B"
    if /i "%%A"=="BackupDir" set "BackupRoot=%%B"
)

if not defined AppPath goto :Setup
if not defined DestDir goto :Setup
if not defined SourceDir goto :Setup

call set "AppPath=%AppPath%"
call set "DestDir=%DestDir%"
call set "SourceDir=%SourceDir%"
call set "BackupRoot=%BackupRoot%"

goto :RunGame

:Setup
set "AppPath="
set "DestDir="
set "SourceDir="
set "BackupRoot="

echo [SETUP] Opening folder selection dialogs...

for /f "delims=" %%I in ('powershell -NoProfile -Sta -Command "Add-Type -AssemblyName System.Windows.Forms; $f=New-Object System.Windows.Forms.OpenFileDialog; $f.Title='Step 1 of 3: Select Game Executable (.exe)'; $f.Filter='Executable files (*.exe)|*.exe|All files (*.*)|*.*'; $f.InitialDirectory=$env:ScriptDir; if($f.ShowDialog() -eq 'OK'){$f.FileName}"') do set "AppPath=%%I"

if not defined AppPath (
    echo [CANCEL] Game executable not selected.
    pause
    exit /b 1
)

for /f "delims=" %%I in ('powershell -NoProfile -Sta -Command "Add-Type -AssemblyName System.Windows.Forms; $d=New-Object System.Windows.Forms.FolderBrowserDialog; $d.Description='Step 2 of 3: Select SYSTEM save folder'; $d.SelectedPath=[Environment]::GetFolderPath('LocalApplicationData'); if($d.ShowDialog() -eq 'OK'){$d.SelectedPath}"') do set "DestDir=%%I"

if not defined DestDir (
    echo [CANCEL] System save folder not selected.
    pause
    exit /b 1
)

for /f "delims=" %%I in ('powershell -NoProfile -Sta -Command "Add-Type -AssemblyName System.Windows.Forms; $d=New-Object System.Windows.Forms.FolderBrowserDialog; $d.Description='Step 3 of 3: Select PORTABLE save folder'; $d.SelectedPath=$env:ScriptDir; if($d.ShowDialog() -eq 'OK'){$d.SelectedPath}"') do set "SourceDir=%%I"

if not defined SourceDir (
    echo [CANCEL] Portable save folder not selected.
    pause
    exit /b 1
)

set "BackupRoot=%SourceDir%_Backups"

powershell -NoProfile -Command "$p='%%'; function Conv($v){ if(-not $v){return $v}; $m=[ordered]@{$env:ScriptDir=$p+'ScriptDir'+$p; $env:LOCALAPPDATA=$p+'LOCALAPPDATA'+$p; $env:APPDATA=$p+'APPDATA'+$p; $env:USERPROFILE=$p+'USERPROFILE'+$p; $env:PUBLIC=$p+'PUBLIC'+$p}; foreach($k in $m.Keys){ if($k -and $v.StartsWith($k,'OrdinalIgnoreCase')){ return $m[$k]+$v.Substring($k.Length) } }; return $v }; @('GameExe='+(Conv $env:AppPath),'SystemSaveDir='+(Conv $env:DestDir),'PortableSaveDir='+(Conv $env:SourceDir),'BackupDir='+(Conv $env:BackupRoot)) | Set-Content -LiteralPath $env:ConfigFile -Encoding Default"

echo [OK] Portable settings saved to "%ConfigFile%".

:RunGame
if not exist "%AppPath%" (
    echo [ERROR] Game executable not found: "%AppPath%"
    echo Delete config.ini or run with --setup parameter.
    pause
    exit /b 1
)

if not exist "%SourceDir%" mkdir "%SourceDir%"
if not exist "%BackupRoot%" mkdir "%BackupRoot%"

dir /b "%SourceDir%" 2>nul | findstr "^" > nul
if not errorlevel 1 (
    for /f %%I in ('powershell -NoProfile -Command "Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'"') do set "Stamp=%%I"
    set "CurrentBackup=%BackupRoot%\Backup_!Stamp!"
    echo Creating backup in "!CurrentBackup!"...
    robocopy "%SourceDir%" "!CurrentBackup!" /e /unicode /r:3 /w:5 /nfl /ndl /njh /njs
    if errorlevel 8 (
        echo [ERROR] Failed to create backup.
        pause
        exit /b 1
    )
)

if not exist "%DestDir%" mkdir "%DestDir%"
echo Copying saves to system folder...
robocopy "%SourceDir%" "%DestDir%" /e /unicode /r:3 /w:5 /nfl /ndl /njh /njs

echo Launching game...
start "" /wait "%AppPath%"

echo Syncing updated saves...
robocopy "%DestDir%" "%SourceDir%" /e /unicode /r:3 /w:5 /nfl /ndl /njh /njs

if defined DestDir if exist "%DestDir%" (
    echo Cleaning up system save folder...
    rd /s /q "%DestDir%"
)

echo Done!
pause
endlocal
