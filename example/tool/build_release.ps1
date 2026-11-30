# Builds the example at a version and compiles its installer into
# release\<version>\SelfUpdateExample-Setup-<version>.exe.
#
#   .\tool\build_release.ps1 -Version 1.0.1
#
# Needs update_config.json (copy update_config.example.json) and Inno Setup 6.
param(
  [Parameter(Mandatory = $true)][string]$Version,
  [int]$BuildNumber = 1
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {

if (-not (Test-Path 'update_config.json')) {
  throw 'update_config.json is missing: copy update_config.example.json and fill it in.'
}
if ($Version -notmatch '^\d+(\.\d+)*$') {
  throw "Version must be dotted numbers, like 1.0.1 (got '$Version')."
}

$iscc = @(
  "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
  "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
  "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 (ISCC.exe) was not found.' }

flutter build windows --release --build-name=$Version --build-number=$BuildNumber --dart-define-from-file=update_config.json
if ($LASTEXITCODE -ne 0) { throw 'flutter build failed.' }

$out = Join-Path $root "release\$Version"
New-Item -ItemType Directory -Force $out | Out-Null
& $iscc "/DAppVersion=$Version" "/O$out" 'installer\example.iss'
if ($LASTEXITCODE -ne 0) { throw 'Inno Setup failed.' }

Write-Host "Built $out\SelfUpdateExample-Setup-$Version.exe"
} finally {
  Pop-Location
}
