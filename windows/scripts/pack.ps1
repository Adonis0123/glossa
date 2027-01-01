[CmdletBinding()]
param(
    [string]$Version = '',
    [ValidateSet('win-x64')][string]$Runtime = 'win-x64',
    [string]$OutputDir = '',
    [string]$ArtifactsPath = '',
    [string]$UpdatePublicKey = '',
    [switch]$SkipTests
)

$ErrorActionPreference = 'Stop'

function Resolve-Dotnet10Exe {
    $userLocal = Join-Path $env:USERPROFILE '.dotnet\dotnet.exe'
    $cmd = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($cmd) {
        $sdks = & $cmd.Source --list-sdks 2>$null
        if ($sdks -match '^10\.') {
            return $cmd.Source
        }
    }
    if (Test-Path $userLocal) {
        return $userLocal
    }
    throw 'Could not locate .NET 10 SDK (dotnet.exe).'
}

$dotnet = Resolve-Dotnet10Exe
$env:DOTNET_ROOT = Split-Path $dotnet -Parent
$env:PATH = "$env:DOTNET_ROOT;$env:PATH"
$windowsRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$appProj = Join-Path $windowsRoot 'src\Glossa.App\Glossa.App.csproj'
$appIcon = Join-Path $windowsRoot 'src\Glossa.App\Assets\AppIcon.ico'
$config = Get-Content -LiteralPath (Join-Path $windowsRoot 'packaging\velopack.json') -Raw | ConvertFrom-Json
$project = [xml](Get-Content -LiteralPath $appProj -Raw)
$vpkVersion = $project.SelectSingleNode("//PackageReference[@Include='Velopack']").Version
if (-not $Version) { $Version = $project.Project.PropertyGroup.Version }
if ($Version -notmatch '^\d+\.\d+\.\d+$' -or -not $vpkVersion) {
    throw 'Expected a release version X.Y.Z and a pinned Velopack package reference.'
}
# WHY: The installer may replace GlossaApp. Settings, models and DPAPI data live separately in Glossa.
if ($config.packId -cne 'GlossaApp' -or $config.mainExe -cne 'Glossa.exe') {
    throw 'Unexpected installation identity in packaging/velopack.json.'
}
if (-not $UpdatePublicKey) { $UpdatePublicKey = $config.ed25519PublicKeyBase64 }
if ($UpdatePublicKey) {
    if ($UpdatePublicKey -cnotmatch '^[A-Za-z0-9+/]{43}=$' -or
        [Convert]::ToBase64String([Convert]::FromBase64String($UpdatePublicKey)) -cne $UpdatePublicKey) {
        throw 'Expected a raw 32-byte Ed25519 public key in canonical Base64.'
    }
} else {
    Write-Host 'No update public key. This package supports manual updates only.'
}

if (-not $OutputDir) { $OutputDir = Join-Path $windowsRoot 'build\releases' }
if (-not $ArtifactsPath) { $ArtifactsPath = Join-Path ([IO.Path]::GetTempPath()) 'glossa-pack-app' }
if (Test-Path -LiteralPath (Join-Path $OutputDir 'releases.win.json.sig')) {
    throw 'Refusing to replace a signed release. Choose a fresh -OutputDir.'
}
if (-not $SkipTests) {
    & $dotnet test (Join-Path $windowsRoot 'Glossa.sln') -c Release -warnaserror -m:1 --artifacts-path $ArtifactsPath --nologo
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

# WHY: Publish into a new native directory so a previous build cannot contribute stale DLLs or checksums.
$stage = Join-Path ([IO.Path]::GetTempPath()) ("Glossa-pack-" + [Guid]::NewGuid().ToString('N'))
$publish = Join-Path $stage 'publish'
$release = Join-Path $stage 'releases'
New-Item -ItemType Directory -Path $publish, $release -Force | Out-Null
try {
    & $dotnet publish $appProj -c Release -r $Runtime --self-contained true --artifacts-path $ArtifactsPath `
        -p:Version=$Version "-p:GlossaUpdatePublicKey=$UpdatePublicKey" -p:DebugType=None -p:DebugSymbols=false -o $publish
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed ($LASTEXITCODE)." }

    # WHY: ONNX Runtime links the native VC++ libraries even in self-contained .NET builds.
    & $dotnet tool exec "vpk@$vpkVersion" --allow-roll-forward -- pack `
        --packId $config.packId --packTitle $config.packTitle --packAuthors $config.packAuthors `
        --packVersion $Version --runtime $Runtime --packDir $publish --mainExe $config.mainExe `
        --icon $appIcon --shortcuts "Desktop,StartMenuRoot" --framework vcredist143-x64 --outputDir $release
    if ($LASTEXITCODE -ne 0) { throw "Velopack $vpkVersion failed ($LASTEXITCODE)." }

    $names = @{
        Installer = 'Glossa-win-Setup.exe'
        Portable = "Glossa-$Runtime-$Version-portable.zip"
        Full = "GlossaApp-$Version-full.nupkg"
    }
    $utf8 = [Text.UTF8Encoding]::new($false)
    $assetsPath = Join-Path $release 'assets.win.json'
    $assets = Get-Content -LiteralPath $assetsPath -Raw | ConvertFrom-Json
    if (Compare-Object -ReferenceObject @($names.Keys) -DifferenceObject @($assets.Type)) {
        throw 'Expected one installer, one portable ZIP and one full package.'
    }
    foreach ($asset in $assets) {
        $name = $names[$asset.Type]
        if (-not $name -or [IO.Path]::GetFileName($asset.RelativeFileName) -cne $asset.RelativeFileName) {
            throw "Unexpected Velopack asset type or path: $($asset.Type)"
        }
        if ($asset.RelativeFileName -cne $name) {
            Rename-Item -LiteralPath (Join-Path $release $asset.RelativeFileName) -NewName $name
            $asset.RelativeFileName = $name
        }
    }
    [IO.File]::WriteAllText($assetsPath, ($assets | ConvertTo-Json -Compress), $utf8)
    $feed = Get-Content -LiteralPath (Join-Path $release 'releases.win.json') -Raw | ConvertFrom-Json
    $full = $feed.Assets | Where-Object Type -eq 'Full'
    $archive = Get-Item -LiteralPath (Join-Path $release $names.Full)
    if ($full.FileName -cne $names.Full -or $full.Version -ne $Version -or $full.PackageId -cne $config.packId -or
        $full.Size -ne $archive.Length -or $full.SHA256 -ne (Get-FileHash -LiteralPath $archive.FullName -Algorithm SHA256).Hash) {
        throw 'Velopack feed does not match the release package.'
    }
    $files = @($names.Values) + @('RELEASES', 'assets.win.json', 'releases.win.json')
    $checksums = foreach ($name in ($files | Sort-Object)) {
        $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $release $name)).Hash.ToLowerInvariant()
        "$hash  $name"
    }
    [IO.File]::WriteAllLines((Join-Path $release 'SHA256SUMS-windows.txt'), [string[]]$checksums, $utf8)
    New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
    foreach ($name in $files + 'SHA256SUMS-windows.txt') {
        Copy-Item -LiteralPath (Join-Path $release $name) -Destination $OutputDir -Force
    }
    Write-Host "Packaged Keyling $Version ($Runtime) with Velopack $vpkVersion into $OutputDir"
} finally {
    [IO.Directory]::Delete($stage, $true)
}
