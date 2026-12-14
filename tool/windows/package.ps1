$ErrorActionPreference = 'Stop'
$release = (Resolve-Path build/windows/x64/runner/Release).Path
$required = @(
    'MusicCardX.exe', 'flutter_windows.dll', 'mcx_background.dll',
    'data/app.so', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin',
    'data/flutter_assets/assets/defaults.json', 'data/flutter_assets/assets/opencc.json'
)
foreach ($file in $required) {
    $item = Get-Item -LiteralPath (Join-Path $release $file)
    if ($item.PSIsContainer -or !$item.Length) { throw "Missing or empty runtime file: $file" }
}
if (Test-Path -LiteralPath "$release/Config") { throw 'Do not package developer configuration.' }
$commit = git rev-parse --verify HEAD
if ($LASTEXITCODE -or ($env:GITHUB_SHA -and $commit -ne $env:GITHUB_SHA)) {
    throw 'Source checkout does not match the workflow commit'
}
git diff --quiet HEAD -- pubspec.yaml pubspec.lock
if ($LASTEXITCODE) { throw 'Package resolution changed pubspec.yaml or pubspec.lock' }
$sdk = flutter --version --machine | ConvertFrom-Json
if ($LASTEXITCODE -or !$sdk.frameworkVersion -or !$sdk.dartSdkVersion) { throw 'Cannot identify Flutter SDK' }
$flutterRoot = $env:FLUTTER_ROOT
if (!$flutterRoot) { $flutterRoot = Split-Path (Split-Path (Get-Command flutter).Source) }
if (!(Test-Path "$flutterRoot/LICENSE")) { throw 'Flutter license not found' }
$dist = (New-Item dist -ItemType Directory -Force).FullName
$names = @('MusicCardX-Windows-app-x64.zip', 'MusicCardX-Flutter-runtime-x64.zip', 'MusicCardX-Windows-source.zip')
foreach ($name in $names + 'SHA256SUMS.txt') {
    if (Test-Path -LiteralPath (Join-Path $dist $name)) { throw "Move the previous dist/$name before packaging" }
}
$work = [IO.Directory]::CreateTempSubdirectory('mcx-package-').FullName
try {
    $bundle = (New-Item "$work/app" -ItemType Directory).FullName
    $runtime = (New-Item "$work/runtime" -ItemType Directory).FullName
    Copy-Item "$release/*" $bundle -Recurse -Force
    # App-local runtime avoids asking portable users for an admin install.
    $vs = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -or !$vs) { throw 'MSVC installation not found' }
    $redist = Get-ChildItem "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory |
        Where-Object { $_.Parent.Parent.Name -match '^\d+\.\d+(\.\d+){0,2}$' } |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
    if (!$redist) { throw 'MSVC redistributable not found' }
    Copy-Item "$($redist.FullName)/*.dll" $bundle -Force
    foreach ($dll in @('vcruntime140.dll', 'msvcp140.dll')) {
        if (!(Test-Path "$bundle/$dll")) { throw "Missing $dll" }
    }
    Copy-Item LICENSE,NOTICE $bundle
    if (Test-Path COPYRIGHT) { Copy-Item COPYRIGHT $bundle }
    Copy-Item LICENSES "$bundle/LICENSES" -Recurse
    Copy-Item assets/licenses "$bundle/third-party-licenses" -Recurse
    Copy-Item docs/windows.md "$bundle/Windows说明.md"

    # Both halves record the actual engine hash, not just the SDK version.
    $engineHash = (Get-FileHash "$bundle/flutter_windows.dll" -Algorithm SHA256).Hash.ToLowerInvariant()
    $metadata = @{
        flutter = $sdk.frameworkVersion
        dart = ($sdk.dartSdkVersion -split ' ')[0]
        platform = 'windows-x64'
        sha256 = $engineHash
        file = 'flutter_windows.dll'
        commit = $commit
    }
    $metadata | ConvertTo-Json | Set-Content "$runtime/flutter-runtime.json" -Encoding utf8
    Copy-Item "$flutterRoot/LICENSE" "$runtime/LICENSE.flutter.txt"
    $metadata | ConvertTo-Json | Set-Content "$bundle/required-flutter-runtime.json" -Encoding utf8

    # The original v1 file manifest describes the combined runtime, before
    # separating flutter_windows.dll; include the new requirement file too.
    $files = Get-ChildItem $bundle -Recurse -File -Force | ForEach-Object {
        @{
            path = [IO.Path]::GetRelativePath($bundle, $_.FullName).Replace('\', '/')
            size = $_.Length
            sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    } | Sort-Object { $_.path }
    @{format='mcx-file-manifest';version=1;commit=$commit;files=@($files)} |
        ConvertTo-Json -Depth 5 | Set-Content "$bundle/files.sha256.json" -Encoding utf8
    Move-Item "$bundle/flutter_windows.dll" "$runtime/flutter_windows.dll"
    [IO.Compression.ZipFile]::CreateFromDirectory($bundle, (Join-Path $dist $names[0]))
    [IO.Compression.ZipFile]::CreateFromDirectory($runtime, (Join-Path $dist $names[1]))
    git archive --format=zip "--output=$dist/$($names[2])" HEAD
    if ($LASTEXITCODE) { throw 'git archive failed' }
    $names | ForEach-Object {
        $digest = (Get-FileHash -LiteralPath (Join-Path $dist $_) -Algorithm SHA256).Hash.ToLowerInvariant()
        "$digest  $_"
    } | Set-Content "$dist/SHA256SUMS.txt" -Encoding utf8
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
