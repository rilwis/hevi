# .\build.ps1        builds ..\dist\Hevi.exe
# .\build.ps1 test   runs the tests
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    # Git for Windows has bash, but it is not always on the path.
    & "$(Split-Path (Split-Path (Get-Command git).Source))\bin\bash.exe" ../shared/tinyasr.sh
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    if ($args[0] -eq 'test') {
        Add-Type -AssemblyName System.Speech
        New-Item -ItemType Directory -Force target | Out-Null
        $voice = New-Object Speech.Synthesis.SpeechSynthesizer
        $voice.SetOutputToWaveFile("$PWD\target\speech.wav", (New-Object Speech.AudioFormat.SpeechAudioFormatInfo 16000, Sixteen, Mono))
        $voice.Speak('Please review this pull request and check whether the code can be shorter.')
        $voice.Dispose()
        cargo test --release --locked -- --nocapture --test-threads 4
        exit $LASTEXITCODE
    }
    cargo build --release --locked
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    New-Item -ItemType Directory -Force ..\dist | Out-Null
    Copy-Item target\release\hevi.exe ..\dist\Hevi.exe
    "$([math]::Round((Get-Item ..\dist\Hevi.exe).Length / 1MB, 2)) MB  dist\Hevi.exe"
} finally { Pop-Location }
