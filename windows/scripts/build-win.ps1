$ErrorActionPreference = "Stop"
$WinDir = Split-Path -Parent $PSScriptRoot
$AppRoot = Split-Path -Parent $WinDir
$Proj = Join-Path $WinDir "VibeEnvStudio\VibeEnvStudio.csproj"
$DistDir = Join-Path $AppRoot "dist"

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
dotnet build $Proj -c Release

$SrcExe = Join-Path $WinDir "VibeEnvStudio\bin\Release\net48\VibeEnvStudio.exe"
$Target = Join-Path $DistDir "VibeEnvStudio-win.exe"
Copy-Item -Force $SrcExe $Target
Write-Host "打包完成: $Target" -ForegroundColor Green
Get-Item $Target | Format-List Name, Length, LastWriteTime
