[CmdletBinding()]
param(
    [string]$Version = '',
    [ValidateSet('win-x64')][string]$Runtime = 'win-x64',
    [string]$ArtifactsPath = '',
    [switch]$SkipPack,
    [switch]$SkipTests
)

$ErrorActionPreference = 'Stop'
$windowsRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$releasesDir = Join-Path $windowsRoot 'build\releases'
$setupExe = Join-Path $releasesDir 'Glossa-win-Setup.exe'
$installedExe = Join-Path $env:LOCALAPPDATA 'GlossaApp\current\Glossa.exe'
$modelsDir = Join-Path $env:LOCALAPPDATA 'Glossa\models'

if (-not $SkipPack) {
    & (Join-Path $PSScriptRoot 'pack.ps1') -Version $Version -Runtime $Runtime -ArtifactsPath $ArtifactsPath -SkipTests:$SkipTests
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

function Get-InstalledGlossa {
    Get-Process -Name Glossa -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -eq $installedExe -and -not $_.HasExited
    }
}

function Get-ModelFiles {
    if (Test-Path -LiteralPath $modelsDir) {
        Get-ChildItem -LiteralPath $modelsDir -Recurse -File | Where-Object Extension -ne '.part'
    }
}

$feed = Get-Content -LiteralPath (Join-Path $releasesDir 'releases.win.json') -Raw | ConvertFrom-Json
$full = $feed.Assets | Where-Object { $_.Type -eq 'Full' -and $_.PackageId -ceq 'GlossaApp' } |
    Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
if (-not $full -or ($Version -and $full.Version -ne $Version)) {
    throw 'Missing or mismatched GlossaApp version. Run pack.ps1 with the intended version first.'
}
$Version = $full.Version
$hashes = @(Get-Content -LiteralPath (Join-Path $releasesDir 'SHA256SUMS-windows.txt'))
$match = @($hashes -match '^[0-9a-f]{64}  Glossa-win-Setup\.exe$')
if ($match.Count -ne 1) { throw 'Missing or ambiguous setup checksum. Rebuild with pack.ps1.' }

# WHY: Run a verified local copy even when the repository is on a UNC share. Keep Downloads untouched.
$temp = Join-Path ([IO.Path]::GetTempPath()) ("Glossa-install-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$nativeSetup = Join-Path $temp 'Glossa-win-Setup.exe'
$setupLog = "$temp.log"
$setup = $null
try {
    Copy-Item -LiteralPath $setupExe -Destination $nativeSetup
    if ((Get-FileHash -LiteralPath $nativeSetup -Algorithm SHA256).Hash -ne $match[0].Substring(0, 64)) {
        throw 'Setup checksum failed. No running application was stopped.'
    }

    $setupInfo = (Get-Item -LiteralPath $nativeSetup).VersionInfo
    if ($setupInfo.ProductName -cne 'Keyling' -or $setupInfo.FileVersion -ne $Version) {
        throw 'Setup version or product does not match the release feed. No running application was stopped.'
    }

    $upgrading = Test-Path -LiteralPath $installedExe
    $before = @(Get-ModelFiles)
    foreach ($proc in @(Get-InstalledGlossa)) {
        Write-Host "Stopping installed Keyling (PID $($proc.Id))..."
        Stop-Process -Id $proc.Id -ErrorAction Stop
        if (-not $proc.WaitForExit(5000)) { throw "Keyling (PID $($proc.Id)) did not exit." }
    }

    $setup = Start-Process -FilePath $nativeSetup -ArgumentList @('--silent', '--log', ('"' + $setupLog + '"')) -PassThru
    if (-not $setup.WaitForExit(180000)) { throw "Setup did not finish within three minutes. Check $setupLog." }
    if ($setup.ExitCode -ne 0) { throw "Setup exited with code $($setup.ExitCode). Check $setupLog." }
} finally {
    if (-not $setup -or $setup.HasExited) { [IO.Directory]::Delete($temp, $true) }
}

$installed = Get-Item -LiteralPath $installedExe
if ([version]$installed.VersionInfo.FileVersion -ne [version]"$Version.0") {
    throw "Installed version does not match $Version. Check $setupLog."
}
foreach ($file in $before) {
    if (-not (Test-Path -LiteralPath $file.FullName) -or (Get-Item -LiteralPath $file.FullName).Length -ne $file.Length) {
        throw 'A previously installed model file is missing or has changed size.'
    }
}
if (-not (Get-InstalledGlossa)) {
    if ($upgrading) {
        Start-Process -FilePath $installedExe -ArgumentList '--autostart'
    } else {
        Start-Process -FilePath $installedExe
    }
}

Start-Sleep -Milliseconds 2500
if (-not (Get-InstalledGlossa)) { throw "Installed Keyling did not stay running. Check $setupLog." }
foreach ($folder in @('Desktop', 'Programs')) {
    $shortcut = Join-Path ([Environment]::GetFolderPath($folder)) 'Keyling.lnk'
    if (-not (Test-Path -LiteralPath $shortcut)) { throw "Keyling shortcut missing from $folder." }
}

Write-Host "Installed Keyling $Version ($Runtime). Verified both shortcuts and $($before.Count) model file sizes."
