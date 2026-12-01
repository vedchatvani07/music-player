$ErrorActionPreference = "Stop"

$env:CARGO_BUILD_JOBS = "1"

Write-Host "Stopping any running MELØ or Tauri instances..."
Stop-Process -Name 'appsdesktop' -Force -ErrorAction SilentlyContinue
Stop-Process -Name 'appdesktop' -Force -ErrorAction SilentlyContinue
Stop-Process -Name 'MELØ' -Force -ErrorAction SilentlyContinue
Stop-Process -Name 'MELO' -Force -ErrorAction SilentlyContinue
Stop-Process -Name 'makensis' -Force -ErrorAction SilentlyContinue
Stop-Process -Name 'cargo' -Force -ErrorAction SilentlyContinue
Stop-Process -Name 'rustc' -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2

# Clean up any existing installers or stale files
Remove-Item -Path "G:\music-player\MELO_setup.exe" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\MELØ_setup.exe" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\MELÃ˜_setup.exe" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\apps\desktop\dist" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\apps\desktop\src-tauri\target\release\bundle\nsis\*" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\apps\desktop\src-tauri\target\release\nsis\x64\*" -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\apps\desktop\src-tauri\target\release\deps\*appsdesktop*" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "G:\music-player\apps\desktop\src-tauri\target\release\incremental\*appsdesktop*" -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "Building fresh production frontend (Vite)..."
Set-Location "G:\music-player\apps\desktop"
npm run build
if ($LASTEXITCODE -ne 0) {
    throw "Frontend build failed with code $LASTEXITCODE"
}

Write-Host "Running production Tauri NSIS build..."
try {
    npm run tauri build
} catch {
    Write-Host "Tauri build completed with exit notification: $($_.Exception.Message)"
}

# Allow Windows file lock from makensis.exe to release
Start-Sleep -Seconds 2

Write-Host "Locating and copying newly built NSIS installer..."
$nsisOutputFile = "G:\music-player\apps\desktop\src-tauri\target\release\nsis\x64\nsis-output.exe"
$nsisDir = "G:\music-player\apps\desktop\src-tauri\target\release\bundle\nsis"
$sourceExe = $null

if (Test-Path $nsisOutputFile) {
    $sourceExe = $nsisOutputFile
} else {
    $bundleExe = Get-ChildItem -Path "$nsisDir/*.exe" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($bundleExe) {
        $sourceExe = $bundleExe.FullName
    }
}

if ($sourceExe -and (Test-Path $sourceExe)) {
    # Use python to copy and normalize exact UTF-8 filename G:\music-player\MELØ_setup.exe and MELO_setup.exe
    Set-Location "G:\music-player"
    python -c "import shutil; shutil.copy2(r'$sourceExe', 'G:/music-player/MEL\u00d8_setup.exe'); shutil.copy2(r'$sourceExe', 'G:/music-player/MELO_setup.exe')"
    $finalItem = Get-ChildItem -Path "G:\music-player" -Filter "*setup.exe" | Where-Object { $_.Name -match "MEL.*setup\.exe" } | Select-Object -First 1
    if ($finalItem) {
        Write-Host "Copied fresh installer to $($finalItem.FullName) ($([math]::Round($finalItem.Length / 1MB, 2)) MB)"
    }
} else {
    throw "NSIS installer was not found in either $nsisOutputFile or $nsisDir!"
}

# Clean any corrupted ANSI files
Remove-Item -Path "G:\music-player\MELÃ˜_setup.exe" -Force -ErrorAction SilentlyContinue

Get-ChildItem -Path "G:\music-player" -Filter "*setup.exe" | Where-Object { $_.Name -match "MEL.*setup\.exe" } | Select-Object FullName, Length, LastWriteTime

Set-Location "G:\music-player"
python export_chat_to_word.py
Write-Host "Build and packaging complete!"
