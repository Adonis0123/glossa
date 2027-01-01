[CmdletBinding()]
param(
    [ValidateSet('win-x64')][string]$Runtime = 'win-x64',
    [string]$ArtifactsPath = '',
    [string]$PublishDir = '',
    [switch]$ShowWindow,
    [switch]$SkipPublish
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
$dotnetRoot = Split-Path $dotnet -Parent
$env:DOTNET_ROOT = $dotnetRoot
$env:PATH = "$dotnetRoot;$env:PATH"

$windowsRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$appProj = Join-Path $windowsRoot 'src\Glossa.App\Glossa.App.csproj'
$baseDir = Join-Path ([IO.Path]::GetTempPath()) 'glossa-run-dev'
if ([string]::IsNullOrWhiteSpace($ArtifactsPath)) {
    $ArtifactsPath = Join-Path $baseDir 'artifacts'
}
if ([string]::IsNullOrWhiteSpace($PublishDir)) {
    $PublishDir = Join-Path $baseDir 'publish'
}

# WHY: Stop running Glossa instances before publishing so locked DLLs in the publish directory and single-instance mutex ownership stay clean.
foreach ($proc in @(Get-Process -Name Glossa -ErrorAction SilentlyContinue)) {
    Write-Host "Stopping existing Keyling (PID $($proc.Id))..."
    Stop-Process -Id $proc.Id -ErrorAction Stop
    if (-not $proc.WaitForExit(5000)) {
        throw "Existing Keyling (PID $($proc.Id)) did not exit within 5s."
    }
}

if (-not $SkipPublish) {
    New-Item -ItemType Directory -Force -Path $PublishDir | Out-Null
    # WHY: Always publish self-contained for live Windows launches so Glossa.exe never depends on a global C:\Program Files\dotnet 10 Desktop Runtime.
    & $dotnet publish $appProj -c Release -r $Runtime --self-contained true --artifacts-path $ArtifactsPath -o $PublishDir --nologo -v minimal
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

$exe = Join-Path $PublishDir 'Glossa.exe'
$coreClr = Join-Path $PublishDir 'coreclr.dll'
if (-not (Test-Path -LiteralPath $exe)) {
    throw "Published Glossa.exe was not found at '$exe'."
}
if (-not (Test-Path -LiteralPath $coreClr)) {
    throw "Published output at '$PublishDir' is not self-contained (missing coreclr.dll)."
}

$launchArgs = if ($ShowWindow) { @() } else { @('--autostart') }
$started = Start-Process -FilePath $exe -ArgumentList $launchArgs -WorkingDirectory $PublishDir -PassThru

# WHY: Confirm the managed CLR actually booted and acquired Glossa's single-instance mutex instead of stalling on a native .NET apphost error dialog.
$mutexName = 'Local\Glossa.Production.v1.Mutex'
$booted = $false
$deadline = [DateTime]::UtcNow.AddSeconds(12)
while ([DateTime]::UtcNow -lt $deadline) {
    $live = Get-Process -Id $started.Id -ErrorAction SilentlyContinue
    if (-not $live -or $live.HasExited) {
        throw "Keyling (PID $($started.Id)) exited prematurely."
    }
    $m = $null
    if ([System.Threading.Mutex]::TryOpenExisting($mutexName, [ref]$m)) {
        $m.Dispose()
        $booted = $true
        break
    }
    Start-Sleep -Milliseconds 200
}

if (-not $booted) {
    throw "Keyling (PID $($started.Id)) did not acquire '$mutexName' within 12s; check for a startup dialog."
}

Write-Output "STARTED SELF-CONTAINED PID=$($started.Id) PATH=$exe"
