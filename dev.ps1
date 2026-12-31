# Puts blood and clang on PATH for this process, then runs: .\dev.ps1 blood <args>
$env:Path = "$env:LOCALAPPDATA\Programs\Blood\bin;C:\Program Files\LLVM\bin;" + $env:Path
Set-Location $PSScriptRoot
if ($args.Count -gt 0) {
    $exe = $args[0]
    $rest = @($args | Select-Object -Skip 1)
    & $exe @rest
    exit $LASTEXITCODE
}
