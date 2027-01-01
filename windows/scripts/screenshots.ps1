[CmdletBinding()]
param(
    [string]$OutputDir = '',
    [string]$ArtifactsPath = '',
    [double]$Dpi = 144,
    [switch]$NoBuild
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
    if ($cmd) {
        return $cmd.Source
    }
    throw 'Could not locate .NET 10 SDK (dotnet.exe).'
}

$dotnet = Resolve-Dotnet10Exe
$dotnetRoot = Split-Path $dotnet -Parent
$env:DOTNET_ROOT = $dotnetRoot
$env:PATH = "$dotnetRoot;$env:PATH"

$windowsRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$appProj = Join-Path $windowsRoot 'src\Glossa.App\Glossa.App.csproj'
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $windowsRoot 'build\screenshots'
}
if ([string]::IsNullOrWhiteSpace($ArtifactsPath)) {
    $ArtifactsPath = Join-Path ([System.IO.Path]::GetTempPath()) 'glossa-build-app'
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

if (-not $NoBuild) {
    Write-Host "Building Glossa.App..."
    & $dotnet build $appProj -c Debug --artifacts-path $ArtifactsPath --nologo -v quiet
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

$appBinDir = Join-Path $ArtifactsPath 'bin\Glossa.App'
$searchRoot = if (Test-Path $appBinDir) { $appBinDir } else { Join-Path $ArtifactsPath 'bin' }
$glossaExe = Get-ChildItem -Path $searchRoot -Filter 'Glossa.exe' -Recurse -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTimeUtc -Descending |
    Select-Object -First 1 -ExpandProperty FullName

if (-not $glossaExe -or -not (Test-Path $glossaExe)) {
    throw "Glossa.exe was not found under '$searchRoot'."
}

$scenes = @(
    'tray-menu',
    'tray-menu-ready',
    'region-picker',
    'settings-shortcuts',
    'settings-screenshots',
    'settings-privacy',
    'settings-read-aloud',
    'settings-updates',
    'popover-hover',
    'popover-draft',
    'popover-paste',
    'popover-fallback',
    'popover-error',
    'writing-working',
    'writing-replaced',
    'writing-restored',
    'writing-kept',
    'writing-hint',
    'image-translate',
    'capture-text',
    'settings-general',
    'settings-engines',
    'onboarding',
    'onboarding-empty',
    'onboarding-downloading',
    'onboarding-error',
    'onboarding-partial',
    'onboarding-runtime'
)

$themes = @('amber', 'blue', 'green', 'neutral')
$appearances = @('light', 'dark')

$jobs = New-Object System.Collections.Generic.List[object]

foreach ($theme in $themes) {
    foreach ($appearance in $appearances) {
        foreach ($scene in $scenes) {
            $fileName = if ($theme -eq 'amber') {
                "$scene-$appearance.png"
            } else {
                "$scene-$theme-$appearance.png"
            }
            $outPath = Join-Path $OutputDir $fileName
            $jobs.Add([ordered]@{
                scene      = $scene
                theme      = $theme
                dark       = ($appearance -eq 'dark')
                lang       = 'en'
                dpi        = $Dpi
                outputPath = $outPath
            })
        }
    }
}

foreach ($appearance in $appearances) {
    foreach ($scene in $scenes) {
        $outPath = Join-Path $OutputDir "$scene-zh-$appearance.png"
        $jobs.Add([ordered]@{
            scene      = $scene
            theme      = 'amber'
            dark       = ($appearance -eq 'dark')
            lang       = 'zh-Hans'
            dpi        = $Dpi
            outputPath = $outPath
        })
    }
}

foreach ($appearance in $appearances) {
    foreach ($scene in @('onboarding', 'onboarding-empty', 'onboarding-error', 'settings-engines', 'settings-general', 'settings-shortcuts', 'tray-menu', 'tray-menu-ready', 'popover-hover', 'popover-draft', 'popover-paste', 'popover-error', 'writing-replaced', 'writing-kept', 'image-translate', 'capture-text')) {
        $jobs.Add([ordered]@{
            scene        = $scene
            dark         = ($appearance -eq 'dark')
            highContrast = $true
            lang         = 'zh-Hans'
            dpi          = $Dpi
            outputPath   = Join-Path $OutputDir "$scene-hc-$appearance.png"
        })
    }
}

$manifestFile = Join-Path ([System.IO.Path]::GetTempPath()) ("glossa-screenshots-" + [Guid]::NewGuid().ToString('N') + ".json")
try {
    $jobs | ConvertTo-Json -Depth 4 | Set-Content -Path $manifestFile -Encoding utf8
    $proc = Start-Process -FilePath $glossaExe -ArgumentList @('--stubs', '--batch-snapshots', ('"' + $manifestFile + '"')) -Wait -PassThru
    if ($proc.ExitCode -ne 0) {
        throw "Batch snapshot render exited with code $($proc.ExitCode)."
    }
} finally {
    if (Test-Path $manifestFile) {
        Remove-Item $manifestFile -Force -ErrorAction SilentlyContinue
    }
}

$rendered = Get-ChildItem -Path $OutputDir -Filter '*.png' -File
Write-Host "Rendered $($rendered.Count) scene screenshots into $OutputDir"
