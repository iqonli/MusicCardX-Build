$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$diag = (New-Item -ItemType Directory -Force 'out/verification').FullName
$installed = (New-Item -ItemType Directory -Force 'out/实测 绿色包').FullName
$from = (New-Item -ItemType Directory -Force 'out/different-cwd').FullName
$exports = (New-Item -ItemType Directory -Force 'out/verification/导出').FullName
Expand-Archive (Get-ChildItem out -Filter '*-APP.zip').FullName $installed
if (Test-Path "$installed/flutter_windows.dll") { throw 'APP contains split Flutter DLL' }
Expand-Archive (Get-ChildItem out -Filter '*-Flutter-DLL.zip').FullName $installed -Force
$required = Get-Content "$installed/required-flutter-runtime.json" -Raw | ConvertFrom-Json
if ((Get-FileHash "$installed/flutter_windows.dll").Hash -ine $required.sha256) { throw 'Flutter DLL hash mismatch' }
New-Item -ItemType Directory -Force "$installed/Config" | Out-Null
@{
  fields=@{title='会飞的猫';artist='测试乐队'}; imageFolder=$exports; style=@{}; musicCardXVersion='1.5.3'
  backgroundStyle='fusionSoft'; exportScale=1.25; textAlignMode='baseline'; imageFormat='png'; seed='19876543'
} | ConvertTo-Json | Set-Content -Encoding utf8NoBOM "$installed/Config/state.json"
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win2 {
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c,string n);
  [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd,int id);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr w,IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h,uint cmd);
  [DllImport("user32.dll",EntryPoint="GetWindowLongPtrW")] public static extern IntPtr Style(IntPtr h,int field);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsClipboardFormatAvailable(uint fmt);
  [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
  [DllImport("user32.dll",SetLastError=true)] public static extern IntPtr SendMessageTimeout(IntPtr h,uint m,IntPtr w,IntPtr l,uint f,uint t,out UIntPtr r);
}
'@
function Wait-For($label, $check, $seconds=25) {
  $deadline = [DateTime]::UtcNow.AddSeconds($seconds)
  do {
    $r = & $check
    if ($r) { return $r }
    Start-Sleep -Milliseconds 140
  } until ([DateTime]::UtcNow -gt $deadline)
  throw "Timed out: $label"
}
function Click-Native([IntPtr]$window,[int]$id) {
  $child = [Win2]::GetDlgItem($window,$id)
  if ($child -eq [IntPtr]::Zero) { throw "Missing button id $id" }
  if (![Win2]::PostMessage($child,0xF5,[IntPtr]::Zero,[IntPtr]::Zero)) { throw "Button not dispatched $id" }
}
$launch = @{
 FilePath="$installed/musiccardx.exe"; WorkingDirectory=$from; ArgumentList='--renderer=skia'
 PassThru=$true; RedirectStandardOutput="$diag/stdout.txt"; RedirectStandardError="$diag/stderr.txt"
}
$timing = [Diagnostics.Stopwatch]::StartNew()
$process = Start-Process @launch
$test = [ordered]@{renderer='Skia'; runner='windows-2025'}
try {
  $preview = Wait-For 'real native preview' {
    $process.Refresh(); if ($process.HasExited) { throw "Application exited with $($process.ExitCode)" }
    $h = [Win2]::FindWindow('MusicCardX.W2.Auxiliary','MusicCardX | 实时预览')
    if ($h -ne [IntPtr]::Zero -and [Win2]::IsWindowVisible($h)) { $h }
  }
  $main = Wait-For 'visible main window' {
    $h = [Win2]::FindWindow('FLUTTER_RUNNER_WIN32_WINDOW','MusicCardX')
    if ($h -ne [IntPtr]::Zero -and [Win2]::IsWindowVisible($h)) { $h }
  }
  $result = [UIntPtr]::Zero
  if ([Win2]::SendMessageTimeout($main,0,[IntPtr]::Zero,[IntPtr]::Zero,2,1500,[ref]$result) -eq [IntPtr]::Zero) { throw 'Main window not responsive' }
  $test['startup'] = 'main and independent preview visible; window responds'
  $test['startupMs'] = $timing.ElapsedMilliseconds
  $test['mainDpi'] = [Win2]::GetDpiForWindow($main)
  $test['previewDpi'] = [Win2]::GetDpiForWindow($preview)
  if (([Win2]::Style($preview,-20).ToInt64() -band 8) -ne 0 -or [Win2]::GetWindow($preview,4) -ne [IntPtr]::Zero) {
    throw 'Preview must be independent and must not be globally topmost'
  }
  $test['independentPreview'] = $true
  $wheel = [IntPtr](120 -shl 16)
  if ([Win2]::SendMessageTimeout($preview,0x020A,$wheel,[IntPtr]::Zero,2,1500,[ref]$result) -eq [IntPtr]::Zero) {
    throw 'Preview stopped pumping messages on zoom'
  }
  $test['previewWheelDispatch'] = 'native wheel dispatched while both windows were visible'
  Start-Sleep -Milliseconds 900
  $timing.Restart()
  Click-Native $preview 105
  $image = Wait-For 'quick save actual PNG' {
    Get-ChildItem $exports -Filter '*.png' | Where-Object Length -gt 24 | Select-Object -First 1
  }
  $bytes = [IO.File]::ReadAllBytes($image.FullName)
  $sig = [BitConverter]::ToString($bytes,0,8)
  $w = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,16))
  $h = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,20))
  if ($sig -ne '89-50-4E-47-0D-0A-1A-0A' -or $w -lt 525 -or $h -ne 500) { throw "Invalid PNG: $sig ${w}x${h}" }
  $test['quickSave'] = "$($image.Name) ${w}x${h}"
  $test['quickSaveMs'] = $timing.ElapsedMilliseconds
  $clipboardBefore = [Win2]::GetClipboardSequenceNumber()
  Click-Native $preview 104
  $null = Wait-For 'actual Windows DIBV5 on clipboard' {
    [Win2]::GetClipboardSequenceNumber() -ne $clipboardBefore -and [Win2]::IsClipboardFormatAvailable(17)
  }
  $test['copy'] = 'CF_DIBV5 available from packaged preview command'
  Click-Native $preview 103
  $test['refresh'] = (Wait-For 'edited seed persisted into portable Config' {
    $state = Get-Content "$installed/Config/state.json" -Raw | ConvertFrom-Json
    if ($state.seed -ne '19876543') { $state.seed }
  })
  $timing.Restart()
  if (![Win2]::PostMessage($main,0x10,[IntPtr]::Zero,[IntPtr]::Zero)) { throw 'Window close was not enqueued' }
  if (!$process.WaitForExit(6500)) { throw 'App did not close within 6.5 seconds' }
  if ($process.ExitCode -ne 0) { throw "Close exit code: $($process.ExitCode)" }
  $test['shutdown'] = 'exited normally'
  $test['shutdownMs'] = $timing.ElapsedMilliseconds
} finally {
  $test | ConvertTo-Json | Set-Content -Encoding utf8 "$diag/smoke.json"
  if (!$process.HasExited) { Stop-Process -Id $process.Id -Force }
}
