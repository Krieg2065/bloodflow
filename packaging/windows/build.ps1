<#
Builds the release exe, dist\BloodFlow-<version>-windows-x64.zip and, when Inno Setup 6 is
installed, the per-user installer dist\BloodFlow-<version>-setup.exe. Needs no administrator.

Needs CMake and the Visual Studio C++ tools for the clean-up helper.

  powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1 [-InstallInno] [-NoInstaller]

-InstallInno  installs Inno Setup for this user through winget if it is missing.
-NoInstaller  makes only the zip.
#>
param([switch]$InstallInno, [switch]$NoInstaller)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$dist = "$root\dist"
$stage = "$root\build\package\BloodFlow"
$models = 'en-ru-uk.tzf', 'silero_vad.onnx', 'tinypar.tpar', 'tinylid.bin'

function Get-Version {
    $line = Select-String -Path "$root\package.blood" -Pattern '^\s*version:\s*"([^"]+)"' | Select-Object -First 1
    if (-not $line) { throw 'package.blood has no version' }
    $line.Matches[0].Groups[1].Value
}

function Build-Exe {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\dev.ps1" blood build tinydictate.main -o 'build\BloodFlow.exe' | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "blood build failed with exit code $LASTEXITCODE" }
}

# GitHub makes the helper in a job of its own and keeps it, as long as nothing it is made of changes.
function Build-Helper {
    if ($env:BLOODFLOW_HELPER_READY -eq '1') {
        if (-not (Test-Path "$root\build\helper\bloodflow-clean.exe")) { throw 'BLOODFLOW_HELPER_READY is set, but there is no helper' }
        return
    }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\helper.ps1" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "the helper build failed with exit code $LASTEXITCODE" }
}

# 2 is the graphical subsystem. Anything else would open a console window.
function Assert-NoConsole([string]$exe) {
    $bytes = [IO.File]::ReadAllBytes($exe)
    $header = [BitConverter]::ToInt32($bytes, 0x3C)
    $subsystem = [BitConverter]::ToUInt16($bytes, $header + 24 + 68)
    if ($subsystem -ne 2) { throw "$exe is not a graphical program (subsystem $subsystem)" }
}

function New-Stage {
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Force "$stage\models", "$stage\fonts", "$stage\licenses" | Out-Null
    Copy-Item "$root\build\BloodFlow.exe" $stage
    Copy-Item "$root\build\helper\bloodflow-clean.exe" $stage
    foreach ($name in $models) { Copy-Item "$root\assets\models\$name" "$stage\models" }
    Copy-Item "$root\assets\fonts\*" "$stage\fonts"
    Copy-Item "$root\LICENSE" "$stage\LICENSE.txt"
    Copy-Item "$PSScriptRoot\THIRD_PARTY_NOTICES.md" $stage
    Copy-Item "$PSScriptRoot\licenses\*" "$stage\licenses"
}

function Find-Inno {
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}

function Build-Installer([string]$version) {
    if (-not (Find-Inno) -and $InstallInno) {
        winget install --id JRSoftware.InnoSetup --exact --scope user --silent --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
    }
    $inno = Find-Inno
    if (-not $inno) {
        Write-Warning 'Inno Setup 6 not found: no installer made. Run again with -InstallInno.'
        return
    }
    & $inno /Qp "/DVersion=$version" "/DStage=$stage" "/DDist=$dist" "$PSScriptRoot\BloodFlow.iss" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE" }
}

$version = Get-Version
if (-not (Select-String -Path "$root\src\update\trust.blood" -Pattern "VERSION: str = `"$version`"" -SimpleMatch)) {
    throw 'src/update/trust.blood names another version than package.blood'
}
Build-Exe
Build-Helper
Assert-NoConsole "$root\build\BloodFlow.exe"
New-Stage
New-Item -ItemType Directory -Force $dist | Out-Null
$zip = "$dist\BloodFlow-$version-windows-x64.zip"
# Windows' own tar writes standard forward-slash names; Compress-Archive in PowerShell 5 does not.
if (Test-Path $zip) { Remove-Item $zip }
& "$env:SystemRoot\System32\tar.exe" -a -c -f $zip -C "$root\build\package" BloodFlow
if ($LASTEXITCODE -ne 0) { throw "tar failed with exit code $LASTEXITCODE" }
if (-not $NoInstaller) { Build-Installer $version }

Get-ChildItem $dist -File | Where-Object { $_.Name -like "BloodFlow-$version-*" -and $_.Extension -ne '.txt' } | ForEach-Object {
    "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.Name
} | Tee-Object -Variable sums | Out-Host
[IO.File]::WriteAllLines("$dist\BloodFlow-$version-SHA256SUMS.txt", [string[]]$sums)
