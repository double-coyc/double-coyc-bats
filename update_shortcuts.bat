@echo off
chcp 65001 >nul
set "DRIVE=%~d0"
set "SCRIPT_DIR=%~dp0"
set "DB_FILE=%SCRIPT_DIR%shortcuts.db"

if not exist "%DB_FILE%" (
    echo Database file not found: %DB_FILE%
    pause
    exit /b 1
)

powershell -NoProfile -Command ^
  "$drive = '%DRIVE%'; " ^
  "$dbPath = '%DB_FILE%'; " ^
  "$ws = New-Object -ComObject WScript.Shell; " ^
  "$lines = Get-Content -LiteralPath $dbPath -Encoding UTF8; " ^
  "$updated = 0; $ok = 0; $errors = 0; " ^
  "" ^
  "foreach ($line in $lines) { " ^
  "  if ([string]::IsNullOrWhiteSpace($line)) { continue }; " ^
  "  $parts = $line -split '\|'; " ^
  "  if ($parts.Count -lt 3) { continue }; " ^
  "  $lnkName = $parts[0]; " ^
  "  $relTarget = $parts[1]; " ^
  "  $relIcon = $parts[2]; " ^
  "" ^
  "  $fullTarget = if ($relTarget.StartsWith('\')) { $drive + $relTarget } else { $relTarget }; " ^
  "  $fullIcon = if ($relIcon.StartsWith('\')) { $drive + $relIcon } else { $relIcon }; " ^
  "  $expectedIconLoc = $fullIcon + ',0'; " ^
  "  $lnkPath = $drive + '\' + $lnkName + '.lnk'; " ^
  "" ^
  "  if (-not (Test-Path -LiteralPath $fullTarget)) { " ^
  "    Write-Host ('[ERROR] Target file not found: ' + $fullTarget) -ForegroundColor Red; " ^
  "    $errors++; continue " ^
  "  }; " ^
  "  if (-not (Test-Path -LiteralPath $fullIcon)) { " ^
  "    Write-Host ('[ERROR] Icon file not found: ' + $fullIcon) -ForegroundColor Red; " ^
  "    $errors++; continue " ^
  "  }; " ^
  "" ^
  "  $needUpdate = $false; " ^
  "  if (-not (Test-Path -LiteralPath $lnkPath)) { " ^
  "    $needUpdate = $true; " ^
  "    $reason = 'shortcut was missing' " ^
  "  } else { " ^
  "    $sc = $ws.CreateShortcut($lnkPath); " ^
  "    $curIcon = $sc.IconLocation; " ^
  "    if ($curIcon -and -not $curIcon.Contains(',')) { $curIcon += ',0' }; " ^
  "    if ($sc.TargetPath -ne $fullTarget -or $curIcon -ne $expectedIconLoc) { " ^
  "      $needUpdate = $true; " ^
  "      $reason = 'drive letter or icon is outdated' " ^
  "    } " ^
  "  }; " ^
  "" ^
  "  if ($needUpdate) { " ^
  "    $sc = $ws.CreateShortcut($lnkPath); " ^
  "    $sc.TargetPath = $fullTarget; " ^
  "    $sc.WorkingDirectory = [System.IO.Path]::GetDirectoryName($fullTarget); " ^
  "    $sc.IconLocation = $expectedIconLoc; " ^
  "    $sc.Save(); " ^
  "    Write-Host ('[UPDATED] ' + $lnkName + '.lnk (' + $reason + ')') -ForegroundColor Yellow; " ^
  "    $updated++ " ^
  "  } else { " ^
  "    Write-Host ('[OK]        ' + $lnkName + '.lnk') -ForegroundColor Green; " ^
  "    $ok++ " ^
  "  } " ^
  "}; " ^
  "Write-Host ''; " ^
  "Write-Host ('Total -> OK: ' + $ok + ', Updated: ' + $updated + ', Errors: ' + $errors)"

echo.
timeout /t 3 >nul
