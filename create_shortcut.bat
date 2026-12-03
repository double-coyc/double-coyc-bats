@echo off
chcp 65001 >nul
set "DRIVE=%~d0"
set "SCRIPT_DIR=%~dp0"
set "DB_FILE=%SCRIPT_DIR%shortcuts.db"
set "ICO_DIR=%DRIVE%\icons"

powershell -NoProfile -Sta -Command ^
  "Add-Type -AssemblyName System.Windows.Forms; " ^
  "$drive = '%DRIVE%'; " ^
  "$dbPath = '%DB_FILE%'; " ^
  "$icoInitDir = if (Test-Path -LiteralPath '%ICO_DIR%') { '%ICO_DIR%' } else { $drive + '\' }; " ^
  "" ^
  "$dlgFile = New-Object System.Windows.Forms.OpenFileDialog; " ^
  "$dlgFile.Title = 'Select target file'; " ^
  "$dlgFile.InitialDirectory = $drive + '\'; " ^
  "$dlgFile.Filter = 'All files (*.*)|*.*|Programs and scripts (*.exe;*.bat;*.cmd)|*.exe;*.bat;*.cmd'; " ^
  "if ($dlgFile.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { Write-Host 'Cancelled.'; exit 2 }; " ^
  "$target = $dlgFile.FileName; " ^
  "" ^
  "$dlgIco = New-Object System.Windows.Forms.OpenFileDialog; " ^
  "$dlgIco.Title = 'Select icon file (.ico)'; " ^
  "$dlgIco.InitialDirectory = $icoInitDir; " ^
  "$dlgIco.Filter = 'Icon files (*.ico)|*.ico|All files (*.*)|*.*'; " ^
  "if ($dlgIco.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { Write-Host 'Icon selection cancelled.'; exit 2 }; " ^
  "$icon = $dlgIco.FileName; " ^
  "" ^
  "$defaultName = [System.IO.Path]::GetFileNameWithoutExtension($target); " ^
  "$inputName = Read-Host ('Enter shortcut name [default: ' + $defaultName + ']'); " ^
  "if ([string]::IsNullOrWhiteSpace($inputName)) { $lnkName = $defaultName } else { $lnkName = $inputName.Trim() }; " ^
  "foreach ($c in [System.IO.Path]::GetInvalidFileNameChars()) { $lnkName = $lnkName.Replace($c, '_') }; " ^
  "" ^
  "$lnkPath = $drive + '\' + $lnkName + '.lnk'; " ^
  "$ws = New-Object -ComObject WScript.Shell; " ^
  "$sc = $ws.CreateShortcut($lnkPath); " ^
  "$sc.TargetPath = $target; " ^
  "$sc.WorkingDirectory = [System.IO.Path]::GetDirectoryName($target); " ^
  "$sc.IconLocation = $icon + ',0'; " ^
  "$sc.Save(); " ^
  "" ^
  "$relTarget = if ($target.StartsWith($drive, [System.StringComparison]::OrdinalIgnoreCase)) { $target.Substring($drive.Length) } else { $target }; " ^
  "$relIcon = if ($icon.StartsWith($drive, [System.StringComparison]::OrdinalIgnoreCase)) { $icon.Substring($drive.Length) } else { $icon }; " ^
  "" ^
  "$lines = @(); " ^
  "if (Test-Path -LiteralPath $dbPath) { " ^
  "  $lines = @(Get-Content -LiteralPath $dbPath -Encoding UTF8 | Where-Object { $_ -and -not $_.StartsWith($lnkName + '|', [System.StringComparison]::OrdinalIgnoreCase) }) " ^
  "}; " ^
  "$lines += ($lnkName + '|' + $relTarget + '|' + $relIcon); " ^
  "[System.IO.File]::WriteAllLines($dbPath, $lines, [System.Text.UTF8Encoding]::new($false)); " ^
  "" ^
  "Write-Host ''; " ^
  "Write-Host ('Shortcut created:  ' + $lnkPath); " ^
  "Write-Host ('Target:         ' + $target); " ^
  "Write-Host ('Icon:           ' + $icon); " ^
  "Write-Host ('Saved to DB:    ' + $dbPath)"

echo.
timeout /t 3 >nul
