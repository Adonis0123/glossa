[CmdletBinding()]
param(
    [ValidateSet(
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
        'popover-fallback',
        'popover-error',
        'image-translate',
        'capture-text',
        'settings-general',
        'settings-engines',
        'onboarding',
        'onboarding-empty',
        'onboarding-downloading',
        'onboarding-error',
        'onboarding-partial',
        'onboarding-runtime')]
    [string]$Scene = 'popover-hover',

    [switch]$Dark,
    [switch]$Light,
    [switch]$HighContrast,

    [ValidateSet('amber', 'blue', 'green', 'neutral')]
    [string]$Theme = 'amber',

    [ValidateSet('en', 'zh-Hans')]
    [string]$Lang = 'en',

    [string]$Snapshot = '',
    [string]$ArtifactsPath = '',
    [switch]$NoBuild,
    [switch]$PassThru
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
if ([string]::IsNullOrWhiteSpace($ArtifactsPath)) {
    $ArtifactsPath = Join-Path ([System.IO.Path]::GetTempPath()) 'glossa-build-app'
}

if (-not $NoBuild) {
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

$cliArgs = @('--stubs', '--preview', $Scene, '--theme', $Theme, '--lang', $Lang)
if ($HighContrast) { $cliArgs += '--high-contrast' }
if ($Dark) {
    $cliArgs += '--dark'
} elseif ($Light) {
    $cliArgs += '--light'
}

if (-not [string]::IsNullOrWhiteSpace($Snapshot)) {
    $cliArgs += @('--snapshot', ('"' + $Snapshot + '"'))
    $proc = Start-Process -FilePath $glossaExe -ArgumentList $cliArgs -Wait -PassThru
    exit $proc.ExitCode
}

$proc = Start-Process -FilePath $glossaExe -ArgumentList $cliArgs -PassThru
if ($PassThru) {
    Write-Output $proc.Id
} else {
    Write-Host "Started Keyling preview ($Scene, theme=$Theme, lang=$Lang) [PID=$($proc.Id)]"
}
