# Runs the real app: takes screenshots, and updates itself from a fake release.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Native {
    public struct Rect { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr w, out Rect r);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr w, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr w, uint message, IntPtr wp, string lp, uint flags, uint wait, out IntPtr result);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr w, uint message, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string type, string title);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr dialog, int id);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr w);
}
'@
[Native]::SetProcessDPIAware() | Out-Null
$shots = New-Item -ItemType Directory -Force target/shots
$work = New-Item -ItemType Directory -Force (Join-Path $env:RUNNER_TEMP 'hevi')
$release = Resolve-Path ../dist/Hevi.exe
"Size: $([math]::Round((Get-Item $release).Length / 1MB, 2)) MB"

# Hevi lives in the notification area: its only window is hidden, so talk to it with messages.
function Window($type, $title) { [Native]::FindWindow($type, $title) }
function Send($window, $message, $wp, $lp = 0) { [Native]::PostMessage($window, $message, [IntPtr]$wp, [IntPtr]$lp) | Out-Null; Start-Sleep 1 }
function Command($id) { Send (Window 'Hevi' 'Hevi') 0x111 $id }
function Quit($process) { Command 3; if (-not $process.WaitForExit(5000)) { throw 'The app did not close' } }
function Menu($name) {
    Send (Window 'Hevi' 'Hevi') 0x8001 0 0x205
    $menu = Window '#32768' ([NullString]::Value)
    if ($menu -eq [IntPtr]::Zero) { throw 'No menu' }
    ShotWindow $menu $name
    Send (Window 'Hevi' 'Hevi') 0x1F 0
}
function ShotWindow($window, $name) {
    $r = New-Object Native+Rect
    [Native]::GetWindowRect($window, [ref]$r) | Out-Null
    $b = New-Object Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
    $g = [Drawing.Graphics]::FromImage($b)
    $dc = $g.GetHdc()
    [Native]::PrintWindow($window, $dc, 2) | Out-Null
    $g.ReleaseHdc($dc)
    $b.Save((Join-Path $shots "$name.png"))
}

function Theme($light) {
    Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' AppsUseLightTheme $light -Type DWord
    $result = [IntPtr]::Zero
    [Native]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [IntPtr]::Zero, 'ImmersiveColorSet', 2, 2000, [ref]$result) | Out-Null
    Start-Sleep 1
}

# First start: it asks where to recognize speech. The cloud needs a key, kept in Credential Manager
$p = Start-Process $release -PassThru
Start-Sleep 3
$choice = Window '#32770' 'Hevi'
if ($choice -eq [IntPtr]::Zero) { throw 'No choice' }
ShotWindow $choice 'choice'
Send $choice 0x466 7
$title = 'OpenAI or ElevenLabs API key'
$dialog = Window '#32770' $title
if ($dialog -eq [IntPtr]::Zero) { throw 'No key dialog' }
ShotWindow $dialog 'key'
$result = [IntPtr]::Zero
[Native]::SendMessageTimeout([Native]::GetDlgItem($dialog, 100), 0xC, [IntPtr]::Zero, 'sk_smoke-test', 2, 2000, [ref]$result) | Out-Null
Send $dialog 0x111 1
if ([Native]::IsWindow($dialog)) { throw 'The key dialog did not close' }
if (-not (cmdkey /list | Select-String 'Hevi API key')) { throw 'The key was not saved' }

# A second copy says so and does not stay
$second = Start-Process $release -PassThru; Start-Sleep 2
$notice = Window '#32770' 'Hevi'
if ($notice -eq [IntPtr]::Zero) { throw 'No notice from the second copy' }
Send $notice 0x10 0 # close: the only button of a message box doesn't have the usual id
if (-not $second.WaitForExit(5000)) { throw 'The second copy stayed' }

Menu 'menu'
Theme 0; Menu 'menu-dark'; Theme 1

# On this computer: download, cancel, download again, delete
$model = "$env:LOCALAPPDATA\Hevi\tinyasr-10"
function Engine { (Get-ItemProperty 'HKCU:\Software\Hevi').Engine }
if ((Engine) -ne 2) { throw 'The cloud was not chosen' }
Command 6
$download = Window '#32770' 'Hevi'
if ($download -eq [IntPtr]::Zero) { throw 'No download window' }
ShotWindow $download 'download'
Send $download 0x466 2
if ([Native]::IsWindow($download)) { throw 'The download was not cancelled' }
if ((Engine) -ne 2) { throw 'Cancelling changed the choice' }
Command 6
for ($i = 0; (Engine) -ne 1; $i++) { if ($i -gt 180) { throw 'The download did not finish' }; Start-Sleep 1 }
if ((Window '#32770' 'Hevi') -ne [IntPtr]::Zero) { throw 'The download window stayed' }
Get-ChildItem $model | ForEach-Object { "$($_.Length) $($_.Name)" }
Menu 'menu-local'
Command 8
if (Test-Path $model) { throw 'The model was not deleted' }
Command 7
if ((Engine) -ne 2) { throw 'Did not go back to the cloud' }

Command 4
$about = Window '#32770' 'About Hevi'
if ($about -eq [IntPtr]::Zero) { throw 'No About window' }
ShotWindow $about 'about'
Send $about 0x466 1
$p.Refresh()
"Memory: $([math]::Round($p.PrivateMemorySize64 / 1MB, 1)) MB"
Quit $p

# With a key saved, it starts without a window
$p = Start-Process $release -PassThru; Start-Sleep 3
if ((Window '#32770' $title) -ne [IntPtr]::Zero) { throw 'Asked for the key again' }
Quit $p
# Not covered: Right Ctrl, the microphone and pasting. CI has no microphone and Hevi ignores simulated keys.

# Updating, with a throwaway key and a local server
$bash = 'C:\Program Files\Git\bin\bash.exe'
$feed = New-Item -ItemType Directory -Force "$work/feed/9.9.9"
Push-Location $work
& $bash -c 'openssl ecparam -name prime256v1 -genkey -noout -out key.pem && openssl ec -in key.pem -pubout -outform DER | tail -c 64 > key.bin'
Pop-Location
$env:APP_UPDATE_KEY = "$work/key.bin"
$env:APP_FEED = 'http://127.0.0.1:8123'
foreach ($v in '1.0.0', '9.9.9') {
    $env:APP_VERSION = $v
    cargo build --release --locked --target-dir target/update
    if ($LASTEXITCODE) { throw 'build' }
    Copy-Item target/update/release/hevi.exe "$work/$v.exe"
}
Copy-Item "$work/9.9.9.exe" "$feed/Hevi.exe"
Set-Content "$work/feed/latest" '{"tag_name":"9.9.9"}'
& $bash ./sign.sh 9.9.9 "$($feed.FullName -replace '\\', '/')/Hevi.exe" "$("$work" -replace '\\', '/')/key.pem"
$server = Start-Process python -ArgumentList '-m', 'http.server', '8123', '--bind', '127.0.0.1', '-d', "$work/feed" -PassThru -WindowStyle Hidden
Start-Sleep 2

$home1 = New-Item -ItemType Directory -Force "$work/app"
$app = "$home1\Hevi.exe"
function Version { (Get-Item $app).VersionInfo.ProductVersion }
function Running { @(Get-Process Hevi -ErrorAction SilentlyContinue | Where-Object Path -eq $app) }
function Fresh { Remove-Item "$home1/*" -Force; Copy-Item "$work/1.0.0.exe" $app; Start-Process $app -ArgumentList '--background' -PassThru }
function Expect($what, $want) { $v = Version; "$what -> $v, running: $((Running).Count), files: $((Get-ChildItem $home1).Name -join ', ')"; if ($v -ne $want) { throw $what } }

$p = Fresh; Start-Sleep 4; Expect 'Before quitting' '1.0.0'
Quit $p; Start-Sleep 1
Expect 'Quit' '9.9.9'
if ((Running).Count) { throw 'Should stay closed' }

$p = Fresh; Start-Sleep 14; Expect 'Left unused' '9.9.9'
if ((Running).Count -ne 1) { throw 'Should have reopened' }
Running | Stop-Process; Start-Sleep 1

$bytes = [IO.File]::ReadAllBytes("$feed/Hevi.exe"); $bytes[5000] = $bytes[5000] -bxor 1; [IO.File]::WriteAllBytes("$feed/Hevi.exe", $bytes)
$p = Fresh; Start-Sleep 12; Expect 'Changed download' '1.0.0'
Menu 'menu-update'
Running | Stop-Process
$server | Stop-Process
