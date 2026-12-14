$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$tag = "MusicCardX-$env:MCX_PACKAGE_VERSION-win2-r2-x64"
$base = 'build/windows/x64/runner/Release'
$dll = Join-Path $base 'flutter_windows.dll'
foreach ($f in @('musiccardx.exe','data/app.so','data/icudtl.dat','data/flutter_assets','flutter_windows.dll','mcx_background.dll','MusicCardXBridge.exe')) {
  if (!(Test-Path (Join-Path $base $f))) { throw "Missing runtime file: $f" }
}
$app = (New-Item -ItemType Directory -Force 'out/app-stage').FullName
$runtime = (New-Item -ItemType Directory -Force 'out/runtime-stage').FullName
Get-ChildItem $base -Force | Where-Object { $_.Name -notin @('flutter_windows.dll','MusicCardXBridge.exe') } | Copy-Item -Destination $app -Recurse
Copy-Item $dll $runtime
Copy-Item LICENSE,NOTICE,COPYRIGHT -Destination $app
Copy-Item LICENSES -Destination $app -Recurse
Copy-Item docs/windows-win2.md -Destination $app
$flutterRoot = Split-Path -Parent (Split-Path -Parent (Get-Command flutter).Source)
Copy-Item (Join-Path $flutterRoot 'LICENSE') (Join-Path $runtime 'Flutter-LICENSE.txt')
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'MSVC installation missing' }
$crt = Get-ChildItem (Join-Path $vs 'VC/Redist/MSVC') -Directory |
  Where-Object { $_.Name -match '^\d+\.\d+\.\d+(\.\d+)?$' } |
  Sort-Object { [version]$_.Name } -Descending |
  ForEach-Object { Get-ChildItem (Join-Path $_.FullName 'x64') -Directory -Filter 'Microsoft.VC*.CRT' -ErrorAction SilentlyContinue } |
  Select-Object -First 1
if (!$crt) { throw 'MSVC x64 redistributable files missing' }
Copy-Item (Join-Path $crt.FullName '*.dll') -Destination $app
$bridge = (New-Item -ItemType Directory -Force 'out/bridge-stage').FullName
Copy-Item (Join-Path $base 'MusicCardXBridge.exe') $bridge
Copy-Item (Join-Path $crt.FullName '*.dll') -Destination $bridge
Copy-Item bridge/foobar/BRIDGE.md,bridge/foobar/MusicCardX-Foobar-Panel.js,bridge/foobar/bridge.cpp,LICENSE -Destination $bridge
Copy-Item LICENSES -Destination $bridge -Recurse
$hash = (Get-FileHash $dll -Algorithm SHA256).Hash.ToLowerInvariant()
@{file='flutter_windows.dll'; flutter='3.47.9'; dart='3.13.7'; sha256=$hash} |
  ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $app 'required-flutter-runtime.json')
Copy-Item (Join-Path $app 'required-flutter-runtime.json') $runtime
@("verName=$($env:MCX_PACKAGE_VERSION.Split('_')[0])","verDate=$env:MCX_VER_DATE","commit=$env:GITHUB_SHA") |
  Set-Content -Encoding utf8 (Join-Path $app 'build-version.txt')
Copy-Item (Join-Path $app 'build-version.txt') $runtime
function Write-Hashes($folder) {
  Get-ChildItem -LiteralPath $folder -Recurse -File | Sort-Object FullName | ForEach-Object {
    "{0} *{1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(),
      [IO.Path]::GetRelativePath($folder, $_.FullName).Replace('\','/')
  } | Set-Content -Encoding utf8 (Join-Path $folder 'SHA256SUMS.txt')
}
Write-Hashes $app
Write-Hashes $runtime
Write-Hashes $bridge
Compress-Archive -Path "$app/*" -DestinationPath "out/$tag-APP.zip"
Compress-Archive -Path "$runtime/*" -DestinationPath "out/$tag-Flutter-DLL.zip"
Compress-Archive -Path "$bridge/*" -DestinationPath "out/$tag-Foobar-Bridge.zip"
git archive --format zip "--output=out/$tag-Source.zip" HEAD
if ($LASTEXITCODE) { exit $LASTEXITCODE }
Get-ChildItem out -Filter '*.zip' | Sort-Object Name | ForEach-Object {
  "{0} *{1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(), $_.Name
} | Set-Content -Encoding utf8 'out/SHA256SUMS.txt'
@("Windows x64: $tag","verDate: $env:MCX_VER_DATE","Flutter runtime SHA-256: $hash") >> $env:GITHUB_STEP_SUMMARY
