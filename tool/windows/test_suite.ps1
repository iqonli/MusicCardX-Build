param([Parameter(Mandatory)][ValidateSet('shared', 'desktop')][string]$Suite)
$ErrorActionPreference = 'Stop'
# Pass relative paths to flutter.bat to stay under cmd.exe's command-line limit.
# Desktop widget and adapter tests must not silently run with MCX_MOBILE_TEST.
$tests = @(Get-ChildItem test -Recurse -Filter '*_test.dart' -File | ForEach-Object {
    $path = [IO.Path]::GetRelativePath($PWD.Path, $_.FullName).Replace('\', '/')
    $desktop = $path -match '(^|/)(desktop|windows)/|/[^/]*(desktop|windows)[^/]*_test\.dart$|/startup_test\.dart$'
    if ($desktop -eq ($Suite -eq 'desktop')) { $path }
} | Sort-Object)
if ($tests.Count -eq 0) { throw "No tests discovered for $Suite" }
New-Item diagnostics -ItemType Directory -Force | Out-Null
$tests | Set-Content "diagnostics/$Suite-tests.list"
$options = @('--no-pub', '--reporter', 'expanded', '--concurrency=2')
if ($Suite -eq 'shared') { $options += '--dart-define=MCX_MOBILE_TEST=true' }
# Only this process gets the test DLL override. The packaged editor must load
# mcx_background.dll from its own release directory.
$previous = $env:MCX_BACKGROUND_LIBRARY
try {
    $env:MCX_BACKGROUND_LIBRARY = (Resolve-Path build/native-tests/Release/mcx_background.dll).Path
    flutter test @options @tests 2>&1 | Tee-Object "diagnostics/$Suite-tests.txt"
    if ($LASTEXITCODE) { throw "flutter test ($Suite) failed with exit code $LASTEXITCODE" }
} finally {
    $env:MCX_BACKGROUND_LIBRARY = $previous
}
