# Windows hosted-runner release test. Never target an existing user installation.
param(
    [ValidateSet('skia','impeller')][string]$Renderer = 'skia',
    [switch]$LegacyExport
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or !$env:RUNNER_TEMP) { throw 'Requires a disposable Windows runner with RUNNER_TEMP' }
$existing = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'IQ Online Studio/MusicCardX/location.json'
if (Test-Path -LiteralPath $existing) { throw 'Refusing to use an existing profile; run on a clean Windows runner.' }
if (Test-Path 'HKCU:\Software\IQ Online Studio\MusicCardX') {
    $pref = Get-ItemProperty 'HKCU:\Software\IQ Online Studio\MusicCardX' -Name impeller -ErrorAction SilentlyContinue
    if ($pref.impeller) { throw 'A pre-existing renderer preference would override the clean-start test.' }
}
Add-Type -AssemblyName System.Drawing
if (-not ('McxWindow' -as [type])) {
    Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class McxWindow {
    [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeout(IntPtr h,uint m,IntPtr w,IntPtr l,uint flags,uint timeout,out IntPtr result);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr parent,uint command);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr parent,int id);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int left,top,right,bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h,out Rect rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h,IntPtr dc,uint flags);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    private delegate bool EnumProc(IntPtr h,IntPtr l);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc p,IntPtr l);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr h,StringBuilder b,int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
    public static IntPtr Find(uint pid, string cls) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, unused) => {
            uint owner;
            GetWindowThreadProcessId(h, out owner);
            if (owner != pid) return true;
            var name = new StringBuilder(128);
            GetClassName(h, name, name.Capacity);
            if (name.ToString() != cls || !IsWindowVisible(h)) return true;
            found = h;
            return false;
        }, IntPtr.Zero);
        return found;
    }
}
'@
}
function Save-WindowImage([IntPtr]$Window, [string]$Filename) {
    # Capture the app window only. Composited/D3D content can be blank on CI;
    # the actual exported PNG, not this diagnostic, is the export assertion.
    try {
        $rect = [McxWindow+Rect]::new()
        if (![McxWindow]::GetWindowRect($Window, [ref]$rect)) { return }
        $image = [Drawing.Bitmap]::new(($rect.right - $rect.left), ($rect.bottom - $rect.top))
        try {
            $graphics = [Drawing.Graphics]::FromImage($image)
            try {
                $dc = $graphics.GetHdc()
                try { $ok = [McxWindow]::PrintWindow($Window, $dc, 2) }
                finally { $graphics.ReleaseHdc($dc) }
                if ($ok) { $image.Save($Filename, [Drawing.Imaging.ImageFormat]::Png) }
            } finally { $graphics.Dispose() }
        } finally { $image.Dispose() }
    } catch { Write-Warning "Window capture unavailable: $_" }
}
function Wait-Editor([scriptblock]$Condition, [string]$Name, [int]$Seconds = 15) {
    $until = [datetime]::UtcNow.AddSeconds($Seconds)
    while (!(& $Condition)) {
        if ($process.HasExited) { throw "Exited before $Name, code $($process.ExitCode)" }
        if ([datetime]::UtcNow -gt $until) { throw "Timeout waiting for $Name" }
        Start-Sleep -Milliseconds 150
    }
}

$case = if ($LegacyExport) { "$Renderer-legacy-export" } else { $Renderer }
$temp = Join-Path $env:RUNNER_TEMP ("MCX 测试 " + [guid]::NewGuid().ToString('N'))
$diagnostics = Join-Path $PWD "diagnostics/$case"
New-Item $temp -ItemType Directory | Out-Null
New-Item $diagnostics -ItemType Directory -Force | Out-Null
$process = $null
$previousReport = $env:MCX_SMOKE_REPORT
$previousLibrary = $env:MCX_BACKGROUND_LIBRARY
$report = Join-Path $temp 'ready.txt'
try {
    Expand-Archive dist/MusicCardX-Windows-app-x64.zip $temp
    if (Test-Path "$temp/flutter_windows.dll") { throw 'Flutter DLL leaked into the APP package' }
    Expand-Archive dist/MusicCardX-Flutter-runtime-x64.zip $temp
    $requirement = Get-Content "$temp/required-flutter-runtime.json" -Raw | ConvertFrom-Json
    $hash = (Get-FileHash "$temp/flutter_windows.dll" -Algorithm SHA256).Hash
    if ($hash -ne $requirement.sha256) { throw 'Flutter runtime does not match APP package' }

    $state = Join-Path $temp 'Config/state.json'
    if ($LegacyExport) {
        New-Item "$temp/Config" -ItemType Directory | Out-Null
        $destination = (New-Item "$temp/快速保存" -ItemType Directory).FullName
        # Use a real 1.5.1-style state, plus a legacy overlap-correction value.
        # No production file or network input is needed.
        @{
            musicCardXVersion='1.5.1'; styleSchemaVersion=16; musicCardXSchemaVersion=1
            fields=@{title='迁移测试';artist='MCX'}; style=@{titleValue=@{size=35;letterSpacing=-1.5}}
            fontOverlapMode='outline'; textAlignMode='center'; exportScale=1.25
            backgroundStyle='fusionSoft'; seed='12345678'; autoCheckUpdates=$false
            imageFolder=$destination; imageFilename='MCX-%title%'; imageFormat='png'
        } | ConvertTo-Json -Depth 6 | Set-Content $state -Encoding utf8NoBOM
    }

    $env:MCX_SMOKE_REPORT = $report
    Remove-Item Env:MCX_BACKGROUND_LIBRARY -ErrorAction SilentlyContinue
    $start = @{
        FilePath="$temp/MusicCardX.exe"; WorkingDirectory=$env:RUNNER_TEMP
        RedirectStandardOutput="$diagnostics/stdout.txt"; RedirectStandardError="$diagnostics/stderr.txt"
        PassThru=$true
    }
    # No CLI switch on the first pass: cover the same path as a double-click.
    if ($Renderer -eq 'impeller' -or $LegacyExport) { $start.ArgumentList = "--renderer=$Renderer" }
    $process = Start-Process @start
    Wait-Editor { (Test-Path $report) -and (Get-Content $report -Raw -ErrorAction SilentlyContinue) -eq 'editor-ready' } 'editor-ready' 90
    $main = [McxWindow]::Find($process.Id, 'MusicCardXDesktop')
    $preview = [McxWindow]::Find($process.Id, 'MusicCardXPreview')
    if ($main -eq [IntPtr]::Zero -or $preview -eq [IntPtr]::Zero -or $main -eq $preview) {
        throw 'Expected distinct, visible workbench and preview windows'
    }
    Save-WindowImage $preview "$diagnostics/preview.png"
    if ($LegacyExport) {
        $button = [McxWindow]::GetDlgItem($preview, 5)
        if ($button -eq [IntPtr]::Zero) { throw 'Quick-save button not found' }
        [void][McxWindow]::SetForegroundWindow($preview)
        # BM_CLICK on the real preview button exercises Dart routing and the
        # same filename, encode and save path as a user click.
        if (![McxWindow]::PostMessage($button, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)) {
            throw 'Could not click Quick save'
        }
        $file = Join-Path $destination 'MCX-迁移测试.png'
        Wait-Editor {
            if (!(Test-Path -LiteralPath $file)) { return $false }
            try {
                $bytes = [IO.File]::ReadAllBytes($file)
                return $bytes.Length -ge 32 -and [Text.Encoding]::ASCII.GetString($bytes, $bytes.Length-8, 4) -eq 'IEND'
            } catch [IO.IOException] { return $false }
        } 'complete quick-saved PNG' 45
        $png = [Drawing.Image]::FromFile($file)
        try {
            if ($png.RawFormat.Guid -ne [Drawing.Imaging.ImageFormat]::Png.Guid -or $png.Height -ne 500) {
                throw "Expected a 400 x 1.25 pixel-high PNG, got $($png.Width) x $($png.Height)"
            }
            "Quick-save verified: $($png.Width) x $($png.Height) PNG"
        } finally { $png.Dispose() }
        Copy-Item $file "$diagnostics/quick-save.png"
    }
    # Exercise the real WM_CLOSE handler, not ShowWindow(SW_HIDE).
    if (![McxWindow]::PostMessage($preview, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)) { throw 'Preview close failed' }
    Wait-Editor { ![McxWindow]::IsWindowVisible($preview) } 'preview to hide'
    if (![McxWindow]::IsWindowVisible($main)) { throw 'Preview close also hid the editor' }
    $child = [McxWindow]::GetWindow($main, 5)
    if ($child -eq [IntPtr]::Zero) { throw 'Missing Flutter child window' }
    [void][McxWindow]::SetForegroundWindow($main)
    $times = @()
    for ($i = 0; $i -lt 40; $i++) {
        if ($i % 10 -eq 0) {
            if (![McxWindow]::SetWindowPos($main,[IntPtr]::Zero,0,0,(900+($i%20)*10),650,6)) {
                throw 'Resize failed'
            }
        }
        $delta = if ($i -lt 20) { -120 } else { 120 }
        $rect = [McxWindow+Rect]::new()
        [void][McxWindow]::GetWindowRect($child,[ref]$rect)
        $x = [int](($rect.left+$rect.right)/2)
        $y = [int](($rect.top+$rect.bottom)/2)
        $point = [IntPtr](($y -shl 16) -bor ($x -band 65535))
        if (![McxWindow]::PostMessage($child,0x20A,[IntPtr]($delta*65536),$point)) { throw 'Wheel event failed' }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $reply = [IntPtr]::Zero
        if ([McxWindow]::SendMessageTimeout($child,0,[IntPtr]::Zero,[IntPtr]::Zero,2,2000,[ref]$reply) -eq [IntPtr]::Zero) {
            throw 'Flutter child window stopped processing native messages'
        }
        $times += $watch.Elapsed.TotalMilliseconds
        Start-Sleep -Milliseconds 25
    }
    $sorted = @($times | Sort-Object)
    @{
        nativeMessageP95Ms=$sorted[[int]($sorted.Count*.95)-1]
        nativeMessageMaxMs=$sorted[-1];samples=$times.Count
        note='WM_NULL responsiveness, not Flutter frame times or an end-user benchmark.'
    } | ConvertTo-Json | Tee-Object "$diagnostics/interaction.json"
    if ([McxWindow]::IsWindowVisible($preview)) { throw 'Preview unexpectedly reopened after close' }
    # The engine batches release frame callbacks. Let the last batch arrive.
    Start-Sleep -Milliseconds 1100
    Save-WindowImage $main "$diagnostics/desktop.png"
    if (![McxWindow]::PostMessage($main,0x10,[IntPtr]::Zero,[IntPtr]::Zero)) { throw 'Main window close failed' }
    if (!$process.WaitForExit(12000)) { throw 'Window close stalled' }
    if ($process.ExitCode -ne 0) { throw "Application exited with code $($process.ExitCode)" }
    $frames = Get-Content "$report.frames.json" -Raw | ConvertFrom-Json
    if ($frames.build.samples -lt 1 -or $frames.raster.samples -lt 1) { throw 'Missing release frame samples' }
    Copy-Item "$report.frames.json" "$diagnostics/frames.json"
    $saved = Get-Content $state -Raw | ConvertFrom-Json
    if ($saved.musicCardXVersion -ne '1.5.3') { throw 'Missing or incompatible 1.5.3 state on close' }
    if ($LegacyExport -and (
            $saved.fontOverlapMode -ne 'oversample' -or $saved.textAlignMode -ne 'middle' -or
            $saved.fields.title -ne '迁移测试' -or $saved.style.titleValue.letterSpacing -ne -1.5 -or
            $saved.exportScale -ne 1.25 -or $saved.seed -ne '12345678')) {
        throw 'Legacy document failed migration or persisted with changed parameters'
    }
    "Passed: $case, independent preview, resize/wheel, graceful close, persisted document."
} catch {
    Get-Content "$diagnostics/stderr.txt" -ErrorAction SilentlyContinue
    Get-Content "$report.log" -ErrorAction SilentlyContinue
    throw
} finally {
    if ($process -and !$process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    if (Test-Path "$report.log") { Copy-Item "$report.log" "$diagnostics/startup.log" -Force }
    $env:MCX_SMOKE_REPORT = $previousReport
    $env:MCX_BACKGROUND_LIBRARY = $previousLibrary
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
