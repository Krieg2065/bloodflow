<#
Builds build\helper\bloodflow-clean.exe, the program that runs the small clean-up model, from helper\ and llama.cpp at a
pinned commit. Needs CMake and the Visual Studio C++ tools. Runs on the processor only, one with AVX2.
#>
$ErrorActionPreference = 'Stop'
$commit = '627e27c65c9c6aa9f737683cecba7d93dff4b99b'
$digest = '574ed6eb3c692bd36a0107406d378f417c98642dc1c0064b0d4265cd1453e550'

$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$work = "$root\build\helper"
$archive = "$work\llama-$commit.tar.gz"
$source = "$work\llama.cpp-$commit"

if (-not (Get-Command cmake -ErrorAction SilentlyContinue)) { throw 'cmake is not on PATH (it comes with the Visual Studio C++ tools)' }
New-Item -ItemType Directory -Force $work | Out-Null
if (-not (Test-Path $archive)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -UseBasicParsing "https://github.com/ggml-org/llama.cpp/archive/$commit.tar.gz" -OutFile "$archive.part"
    Move-Item "$archive.part" $archive
}
if ((Get-FileHash $archive -Algorithm SHA256).Hash.ToLower() -ne $digest) { throw "$archive is not the expected llama.cpp source" }
if (-not (Test-Path $source)) {
    & "$env:SystemRoot\System32\tar.exe" -xzf $archive -C $work
    if ($LASTEXITCODE -ne 0) { throw "tar failed with exit code $LASTEXITCODE" }
}

# The runtime is linked in, so that nothing has to be installed beside it.
& cmake -S "$root\helper" -B "$work\cmake" -A x64 "-DLLAMA_SOURCE=$source" -DCMAKE_POLICY_DEFAULT_CMP0091=NEW `
    -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_BMI2=ON | Out-Host
if ($LASTEXITCODE -ne 0) { throw "cmake failed with exit code $LASTEXITCODE" }
& cmake --build "$work\cmake" --config Release --target bloodflow-clean --parallel | Out-Host
if ($LASTEXITCODE -ne 0) { throw "the helper build failed with exit code $LASTEXITCODE" }
Copy-Item "$work\cmake\Release\bloodflow-clean.exe" "$work\bloodflow-clean.exe"
