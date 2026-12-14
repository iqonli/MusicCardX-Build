$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$diag = (New-Item -ItemType Directory -Force 'out/verification').FullName
$installed = (New-Item -ItemType Directory -Force 'out/实测 绿色包').FullName
$bridgeBundle = (New-Item -ItemType Directory -Force 'out/foobar-bridge-smoke').FullName
$from = (New-Item -ItemType Directory -Force 'out/different-cwd').FullName
$exports = (New-Item -ItemType Directory -Force 'out/verification/导出').FullName
Expand-Archive (Get-ChildItem out -Filter '*-APP.zip').FullName $installed
if (Test-Path "$installed/flutter_windows.dll") { throw 'APP contains split Flutter DLL' }
Expand-Archive (Get-ChildItem out -Filter '*-Flutter-DLL.zip').FullName $installed -Force
Expand-Archive (Get-ChildItem out -Filter '*-Foobar-Bridge.zip').FullName $bridgeBundle
$required = Get-Content "$installed/required-flutter-runtime.json" -Raw | ConvertFrom-Json
if ((Get-FileHash "$installed/flutter_windows.dll").Hash -ine $required.sha256) { throw 'Flutter DLL hash mismatch' }
New-Item -ItemType Directory -Force "$installed/Config" | Out-Null
@{
  fields=@{title='会飞的猫';artist='测试乐队'}; imageFolder=$exports; style=@{}; musicCardXVersion='1.5.3'
  backgroundStyle='fusionSoft'; exportScale=1.25; textAlignMode='baseline'; imageFormat='png'; seed='19876543'
} | ConvertTo-Json | Set-Content -Encoding utf8NoBOM "$installed/Config/state.json"
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Win2 {
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c,string n);
  [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd,int id);
  [DllImport("user32.dll",CharSet=CharSet.Unicode,EntryPoint="SendMessageW")] public static extern IntPtr GetText(IntPtr h,uint m,IntPtr w,StringBuilder l);
  [DllImport("user32.dll",CharSet=CharSet.Unicode,EntryPoint="SendMessageW")] public static extern IntPtr SetText(IntPtr h,uint m,IntPtr w,string l);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h,ref POINT p);
  public struct POINT {public int X,Y;}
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
function Read-NativeText([IntPtr]$window,[int]$id) {
  $child = [Win2]::GetDlgItem($window,$id)
  if ($child -eq [IntPtr]::Zero) { return '' }
  $buffer = [Text.StringBuilder]::new(1024)
  $null = [Win2]::GetText($child,0xD,[IntPtr]$buffer.Capacity,$buffer)
  return $buffer.ToString()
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
  $test['originalPixelPreview'] = (Wait-For 'original pixel-buffer size at 100%' {
    $content = Read-NativeText $preview 114
    if ($content -match '原图 525×500\s+100%') { $content }
  })
  $cursor = [Win2+POINT]::new()
  $cursor.X = 220; $cursor.Y = 200
  $null = [Win2]::ClientToScreen($preview,[ref]$cursor)
  $wheel = [IntPtr](120 -shl 16)
  $point = [IntPtr]((($cursor.Y -band 0xffff) -shl 16) -bor ($cursor.X -band 0xffff))
  if ([Win2]::SendMessageTimeout($preview,0x020A,$wheel,$point,2,1500,[ref]$result) -eq [IntPtr]::Zero) {
    throw 'Preview stopped pumping messages on zoom'
  }
  $null = Wait-For 'actual native preview zoom' {
    (Read-NativeText $preview 114) -match '原图 .+116%'
  }
  Click-Native $preview 113
  $null = Wait-For 'native zoom reset' { (Read-NativeText $preview 114) -match '原图 .+100%' }
  $down = [IntPtr]((200 -shl 16) -bor 220)
  $move = [IntPtr]((250 -shl 16) -bor 300)
  $events = @(
    @{type=0x0201; keys=1; pos=$down},
    @{type=0x0200; keys=1; pos=$move},
    @{type=0x0202; keys=0; pos=$move}
  )
  foreach ($event in $events) {
    if ([Win2]::SendMessageTimeout($preview,[uint32]$event.type,[IntPtr]$event.keys,$event.pos,2,1500,[ref]$result) -eq [IntPtr]::Zero) {
      throw 'Preview did not handle drag event'
    }
  }
  $test['originalPixelDrag'] = (Wait-For 'actual native pan state' {
    $value = Read-NativeText $preview 114
    if ($value -match '100%\s+平移 80,50') { $value }
  })
  Click-Native $preview 115
  $fair = Wait-For 'native gallery visible and row height control created' {
    $h = [Win2]::FindWindow('MusicCardX.W2.Auxiliary','MusicCardX | 种子博览会')
    if ($h -ne [IntPtr]::Zero -and [Win2]::GetDlgItem($h,111) -ne [IntPtr]::Zero) { $h }
  }
  $row = [Win2]::GetDlgItem($fair,111)
  $null = [Win2]::SetText($row,0xC,[IntPtr]::Zero,'245')
  if ([Win2]::SendMessageTimeout($fair,0x0111,[IntPtr]((0x0200 -shl 16) -bor 111),$row,2,1500,[ref]$result) -eq [IntPtr]::Zero) {
    throw 'Could not deliver row-height edit'
  }
  $rowPref = Get-ItemPropertyValue 'HKCU:\Software\IQ Online Studio\MusicCardX-Win2' 'fairRowHeight'
  if ($rowPref -ne 245 -or (Read-NativeText $fair 111) -ne '245') { throw 'Gallery row height did not persist' }
  $test['galleryRowHeight'] = $rowPref
  $null = [Win2]::PostMessage($fair,0x10,[IntPtr]::Zero,[IntPtr]::Zero)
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
  # Drive the real courier and the actual packaged MCX GUI; the playlist stage
  # itself uses fixture data rather than installing third-party foobar software.
  $bridgeRoot = Join-Path $env:LOCALAPPDATA 'IQ Online Studio/MusicCardX/FoobarBridgeV1'
  $draft = (New-Item -ItemType Directory -Force (Join-Path $bridgeRoot 'draft')).FullName
  $request = [Guid]::NewGuid().ToString('N')
  @{
    v=1; request=$request; source='foobar2000'; event='selection'
    fields=@{title='foobar 桥收到的歌'; artist='桥接测试'}
    lyrics="桥收到的歌词"; cover=$true
  } | ConvertTo-Json | Set-Content -Encoding utf8NoBOM (Join-Path $draft "$request.json")
  Copy-Item $image.FullName (Join-Path $draft "$request.png")
  $courier = Start-Process (Join-Path $bridgeBundle 'MusicCardXBridge.exe') -ArgumentList @('--send',$request) -Wait -PassThru
  if ($courier.ExitCode -ne 0) { throw "Native courier exit code: $($courier.ExitCode)" }
  $prompt = Wait-For 'real MCX confirmation before modifying the current song' {
    $h = [Win2]::FindWindow('#32770','MusicCardX | foobar2000')
    if ($h -ne [IntPtr]::Zero -and [Win2]::IsWindowVisible($h)) { $h }
  }
  $before = Get-Content "$installed/Config/state.json" -Raw | ConvertFrom-Json
  if ($before.fields.title -ne '会飞的猫') { throw 'Bridge changed song before approval' }
  Click-Native $prompt 6
  $receipt = Join-Path $bridgeRoot "receipts/$request.txt"
  $test['foobarReceipt'] = Wait-For 'bridge acknowledgement' {
    if (Test-Path $receipt) { (Get-Content -Raw $receipt).Trim() }
  }
  if ($test['foobarReceipt'] -ne 'applied') { throw 'Bridge rejected the valid request' }
  $song = Get-Content "$installed/Config/state.json" -Raw | ConvertFrom-Json
  if ($song.fields.title -ne 'foobar 桥收到的歌' -or $song.lyrics.text -ne '桥收到的歌词') {
    throw 'Bridge failed to apply song or lyrics'
  }
  $path = $song.coverPath -replace '^@MCX/',''
  if ((Get-FileHash (Join-Path "$installed/Config" $path)).Hash -ne (Get-FileHash $image.FullName).Hash) {
    throw 'Bridge failed to preserve cover bytes'
  }
  $test['foobarCover'] = 'PNG preserved byte for byte after explicit confirmation'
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
