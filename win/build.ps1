# .\build.ps1        builds ..\dist\Hevi.exe
# .\build.ps1 test   runs the tests
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    if ($args[0] -eq 'test') {
        cargo test --release --locked -- --nocapture --test-threads 4
        exit $LASTEXITCODE
    }
    cargo build --release --locked
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    New-Item -ItemType Directory -Force ..\dist | Out-Null
    Copy-Item target\release\hevi.exe ..\dist\Hevi.exe
    "$([math]::Round((Get-Item ..\dist\Hevi.exe).Length / 1MB, 2)) MB  dist\Hevi.exe"
} finally { Pop-Location }
