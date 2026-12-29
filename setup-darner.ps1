<#
.SYNOPSIS
    Modular Darner setup, updater, builder, and launcher for Windows (PowerShell 5.1+).

.DESCRIPTION
    Works out-of-the-box on a fresh Windows 10/11 PC (Windows PowerShell 5.1 compatible).
    Double-click Darner.cmd (or run `darner` from any terminal once installed to PATH) for an
    interactive menu, or invoke any modular path directly:

      -Action install  : Full new-PC setup (optional resumable download, extract & delete zips,
                         NVIDIA driver check/update, VC++ Redist, Git, VS 2022 C++ Build Tools +
                         Windows SDK/dxc.exe, Rust, clone latest tagged release of Darner,
                         compile, Agility SDK, DLSS/FSR, NVIDIA shader heap, and install `darner`
                         to User PATH + Desktop shortcut).
      -Action compile  : Rebuild Darner from source (release or diag) and verify runtime files.
      -Action update   : Pull latest tagged release of Darner, check NVIDIA driver, and rebuild.
      -Action play     : Launch Darner against the unpacked game folder.
      -Action preload       : Precompile shaders ahead of time (--used or --all).
      -Action download      : Download game archives to ~/Downloads (resumable, with progress bar).
      -Action driver        : Check and update the NVIDIA GeForce Game Ready Driver.
      -Action xsemu-install  : Install/update XSEmu Launcher + Desktop shortcut + Darner save backup/sync.
      -Action xsemu          : Launch XSEmu Launcher.
      -Action migrate-saves  : Two-way save sync between Darner and installed XSEmu runners (checks newer/changed files, one confirm + backups).
      -Action menyoo-install : Build Menyoo DX12 (Trainer + Co-Op) from source and install into XSEmu VODKA.
      -Action menu           : Interactive menu (default when double-clicked or called with no action).

    This manager script automatically checks GitHub for newer versions on every run.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\setup-darner.ps1
    powershell -ExecutionPolicy Bypass -File .\setup-darner.ps1 -Action install
    powershell -ExecutionPolicy Bypass -File .\setup-darner.ps1 -Action update
    powershell -ExecutionPolicy Bypass -File .\setup-darner.ps1 -Action compile -BuildProfile diag
    powershell -ExecutionPolicy Bypass -File .\setup-darner.ps1 -Action play
    powershell -ExecutionPolicy Bypass -File .\setup-darner.ps1 -Action install -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [ValidateSet('menu', 'install', 'compile', 'update', 'play', 'preload', 'download', 'driver', 'xsemu-install', 'xsemu', 'migrate-saves', 'menyoo-install', 'help')]
    [string]$Action = 'menu',

    [string]$InstallDir = '',
    [string]$XSEmuDir = '',
    [string]$GameDir = '',
    [string]$DownloadsDir = (Join-Path $HOME 'Downloads'),
    [string]$GameZipUrl = '',
    [string]$CompanionZipUrl = '',
    [string]$RepoUrl = 'https://git.gtahub.st/TrustNo1/Darner.git',
    [string]$Branch = '',

    [ValidateSet('release', 'diag')]
    [string]$BuildProfile = '',

    [string]$LocalDarnerExe = '',
    [string]$AgilityVersion = '1.620.2',

    # Optional GitHub raw base URL for auto-updating setup-darner.ps1 and Darner.cmd, e.g.:
    #   https://raw.githubusercontent.com/<owner>/<repo>/main
    [string]$ScriptRepo = '',

    [ValidateSet('', 'series-s', 'series-x')]
    [string]$Console = '',

    [string[]]$ExtraArgs = @(),

    [switch]$KeepZips,
    [switch]$RunTests,
    [switch]$SkipExtract,
    [switch]$SkipDriverCheck,
    [switch]$SkipPrereqs,
    [switch]$SkipBuild,
    [switch]$SkipUpscalers,
    [switch]$SkipNvProfile,
    [switch]$SkipPathInstall,
    [switch]$SkipSelfUpdate,
    [switch]$PauseOnExit,
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ===========================================================================
# Configuration & Constants
# ===========================================================================
$ScriptVersion = '1.2.9'
$DefaultScriptRepo = 'https://raw.githubusercontent.com/cadfan/darner-setup/main'
$XSEmuReleaseApi = 'https://api.github.com/repos/zortos293/XSEmu/releases/latest'
$MenyooRepoUrl = 'https://github.com/joeplenty/menyoo-dx12.git'

$ManagerDir = Join-Path $env:LOCALAPPDATA 'DarnerManager'
$ConfigPath = Join-Path $ManagerDir 'config.json'

# Windows PowerShell 5.1 defaults to TLS 1.0/1.1 on some fresh installs; force TLS 1.2.
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    # Ignore if already configured by OS policy.
}

# Pre-import CimCmdlets without WhatIf noise in Windows PowerShell 5.1.
$savedWhatIf = $WhatIfPreference
$WhatIfPreference = $false
try { Import-Module CimCmdlets -ErrorAction SilentlyContinue } finally { $WhatIfPreference = $savedWhatIf }

$script:Warnings = New-Object System.Collections.Generic.List[string]
$script:StepNumber = 0
$script:TotalSteps = 0
$script:TempDir = Join-Path $env:TEMP ("darner-setup-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$script:HasNvidia = $false
$script:HasAmd = $false
$script:HasIntel = $false
$script:IsLaptopGpu = $false

# ===========================================================================
# Persistent Config Helpers
# ===========================================================================

function Load-ManagerConfig {
    $cfg = @{
        InstallDir     = (Join-Path $HOME 'Darner')
        XSEmuDir       = (Join-Path $env:LOCALAPPDATA 'XSEmuLauncher')
        GameDir        = ''
        BuildProfile   = 'release'
        LocalDarnerExe = ''
        ScriptRepo     = $DefaultScriptRepo
        RepoUrl        = 'https://git.gtahub.st/TrustNo1/Darner.git'
        Branch         = ''
    }
    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @($cfg.Keys)) {
                if ($raw.PSObject.Properties.Name -contains $k) {
                    $val = $raw.$k
                    if ($null -ne $val -and -not [string]::IsNullOrWhiteSpace([string]$val)) {
                        $cfg[$k] = [string]$val
                    }
                }
            }
        } catch {
            # Ignore corrupt config and use defaults.
        }
    }
    return $cfg
}

function Save-ManagerConfig {
    param([hashtable]$Config)
    if (-not $PSCmdlet.ShouldProcess($ConfigPath, 'Save DarnerManager config')) {
        return
    }
    New-Item -ItemType Directory -Force -Path $ManagerDir | Out-Null
    $Config | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
}

# Resolve effective settings (CLI params override saved config, which overrides defaults).
$script:Config = Load-ManagerConfig
if (-not [string]::IsNullOrWhiteSpace($InstallDir))     { $script:Config.InstallDir = $InstallDir }
if (-not [string]::IsNullOrWhiteSpace($XSEmuDir))       { $script:Config.XSEmuDir = $XSEmuDir }
if (-not [string]::IsNullOrWhiteSpace($GameDir))        { $script:Config.GameDir = $GameDir }
if (-not [string]::IsNullOrWhiteSpace($BuildProfile))   { $script:Config.BuildProfile = $BuildProfile }
if (-not [string]::IsNullOrWhiteSpace($LocalDarnerExe)) { $script:Config.LocalDarnerExe = $LocalDarnerExe }
if (-not [string]::IsNullOrWhiteSpace($ScriptRepo))     { $script:Config.ScriptRepo = $ScriptRepo }
if ($PSBoundParameters.ContainsKey('RepoUrl'))           { $script:Config.RepoUrl = $RepoUrl }
if ($PSBoundParameters.ContainsKey('Branch'))            { $script:Config.Branch = $Branch }

# ===========================================================================
# UI & Utility Helpers
# ===========================================================================

function Write-Banner {
    param([string]$Subtitle = "Darner Manager v$ScriptVersion")
    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ("  {0}" -f $Subtitle) -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ''
}

function Reset-Steps {
    param([int]$Total)
    $script:StepNumber = 0
    $script:TotalSteps = $Total
}

function Write-Step {
    param([string]$Title)
    $script:StepNumber++
    Write-Host ''
    if ($script:TotalSteps -gt 0) {
        Write-Host ("[{0}/{1}] {2}" -f $script:StepNumber, $script:TotalSteps, $Title) -ForegroundColor Cyan
    } else {
        Write-Host ("[*] {0}" -f $Title) -ForegroundColor Cyan
    }
    Write-Host ('-' * 60) -ForegroundColor DarkGray
}

function Write-Ok {
    param([string]$Message)
    Write-Host "  [OK] $Message" -ForegroundColor Green
}

function Write-Info {
    param([string]$Message)
    Write-Host "  [..] $Message" -ForegroundColor Gray
}

function Write-Warn {
    param([string]$Message)
    Write-Host "  [!!] $Message" -ForegroundColor Yellow
    $script:Warnings.Add($Message) | Out-Null
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Refresh-SessionPath {
    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($segment in @($machinePath, $userPath)) {
        if (-not [string]::IsNullOrWhiteSpace($segment)) {
            foreach ($p in ($segment -split ';')) {
                $trimmed = $p.Trim()
                if ($trimmed -and -not $parts.Contains($trimmed)) {
                    $parts.Add($trimmed) | Out-Null
                }
            }
        }
    }
    $cargoBin = Join-Path $HOME '.cargo\bin'
    if ((Test-Path -LiteralPath $cargoBin) -and -not $parts.Contains($cargoBin)) {
        $parts.Add($cargoBin) | Out-Null
    }
    $env:Path = ($parts -join ';')
}

function Test-CommandExists {
    param([string]$Name)
    return ($null -ne (Get-Command $Name -ErrorAction SilentlyContinue))
}

function Test-ZipHasEocd {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($fs.Length -lt 22) { return $false }
        $tailLen = [int][Math]::Min($fs.Length, 65557)
        $null = $fs.Seek($fs.Length - $tailLen, [System.IO.SeekOrigin]::Begin)
        $buf = New-Object byte[] $tailLen
        $read = 0
        while ($read -lt $tailLen) {
            $n = $fs.Read($buf, $read, $tailLen - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        for ($i = $read - 22; $i -ge 0; $i--) {
            if ($buf[$i] -eq 0x50 -and $buf[$i + 1] -eq 0x4B -and $buf[$i + 2] -eq 0x05 -and $buf[$i + 3] -eq 0x06) {
                return $true
            }
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

function Invoke-NativeQuiet {
    # Windows PowerShell 5.1 converts native stderr into terminating ErrorRecords when
    # $ErrorActionPreference is 'Stop' and stderr is redirected (2>$null or 2>&1).
    param([Parameter(Mandatory = $true)][scriptblock]$ScriptBlock)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return (& $ScriptBlock 2>$null)
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Invoke-NativeMerged {
    param([Parameter(Mandatory = $true)][scriptblock]$ScriptBlock)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return (& $ScriptBlock 2>&1 | ForEach-Object { "$_" })
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Test-ZipIsEncrypted {
    # Inspect the first local file header's general-purpose bit flag (offset 6, bit 0 = encrypted).
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $fs = $null
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        if ($fs.Length -lt 30) { return $false }
        $hdr = New-Object byte[] 30
        $read = $fs.Read($hdr, 0, 30)
        if ($read -lt 30) { return $false }
        # Local file header signature: 0x50 0x4B 0x03 0x04
        if ($hdr[0] -eq 0x50 -and $hdr[1] -eq 0x4B -and $hdr[2] -eq 0x03 -and $hdr[3] -eq 0x04) {
            return (($hdr[6] -band 0x01) -ne 0)
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

function Find-SevenZipExe {
    $onPath = Get-Command '7z.exe' -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    foreach ($candidate in @(
        "$env:ProgramFiles\7-Zip\7z.exe",
        "${env:ProgramFiles(x86)}\7-Zip\7z.exe"
    )) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

function Get-RemoteContentLength {
    param([Parameter(Mandatory = $true)][string]$Url)
    try {
        $headers = Invoke-NativeQuiet { & curl.exe -sIL --connect-timeout 15 --max-time 30 $Url }
        if ($LASTEXITCODE -eq 0 -and $headers) {
            $matchesCL = @($headers | Where-Object { $_ -match '(?i)^content-length:\s*(\d+)\s*$' })
            if ($matchesCL.Count -gt 0) {
                if ($matchesCL[-1] -match '(\d+)') {
                    return [int64]$Matches[1]
                }
            }
        }
    } catch { }
    return [int64]-1
}

function Invoke-DownloadFile {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Destination,
        [switch]$Resumable
    )
    if ($Resumable -and (Test-CommandExists 'curl.exe')) {
        # Windows 10/11 built-in curl.exe supports HTTP resume (-C -) and a live progress bar.
        # Auto-retry on transient drops (e.g. code 18 partial transfer, 28 stall/timeout, 56 recv reset)
        # instead of falling back to non-resumable Invoke-WebRequest (which would wipe partial progress).
        $remoteSize = Get-RemoteContentLength -Url $Url
        $isZip = $Destination -match '(?i)\.zip$'
        if (Test-Path -LiteralPath $Destination) {
            $existingSize = (Get-Item -LiteralPath $Destination).Length
            if ($remoteSize -gt 0 -and $existingSize -eq $remoteSize) {
                if (-not $isZip -or (Test-ZipHasEocd -Path $Destination)) {
                    Write-Ok ("Already complete ({0:N1} MB); skipping download." -f ($existingSize / 1MB))
                    return
                }
            } elseif ($remoteSize -gt 0 -and $existingSize -gt $remoteSize) {
                Write-Warn "Existing partial file is larger than remote size ($existingSize > $remoteSize); restarting download..."
                Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
            }
        }

        $maxAttempts = 30
        $attempt = 0
        $lastSize = if (Test-Path -LiteralPath $Destination) { (Get-Item -LiteralPath $Destination).Length } else { [int64]0 }
        $stalledAttempts = 0

        while ($attempt -lt $maxAttempts) {
            $attempt++
            & curl.exe -fL -C - --connect-timeout 30 --speed-limit 10240 --speed-time 60 --progress-bar -o $Destination $Url
            $rc = $LASTEXITCODE
            $curSize = if (Test-Path -LiteralPath $Destination) { (Get-Item -LiteralPath $Destination).Length } else { [int64]0 }

            if ($rc -eq 0) {
                if ($remoteSize -gt 0 -and $curSize -lt $remoteSize) {
                    Write-Warn ("Download ended early ({0:N1} / {1:N1} MB). Resuming..." -f ($curSize / 1MB), ($remoteSize / 1MB))
                } else {
                    return
                }
            } elseif ($rc -eq 33) {
                # HTTP range error: either already at EOF or server rejected Range header.
                if ($remoteSize -gt 0 -and $curSize -eq $remoteSize) {
                    return
                }
                if ($isZip -and (Test-ZipHasEocd -Path $Destination)) {
                    return
                }
                throw "Server rejected resume (curl code 33) at $curSize bytes. Delete the partial file and try again, or use a torrent."
            }

            if ($curSize -gt $lastSize) {
                $stalledAttempts = 0
                $lastSize = $curSize
            } else {
                $stalledAttempts++
            }

            if ($attempt -ge $maxAttempts -or $stalledAttempts -ge 8) {
                throw ("Download failed after {0} attempt(s) (curl code {1}, {2:N1} MB saved). Re-run Darner Manager to resume from where it stopped." -f $attempt, $rc, ($curSize / 1MB))
            }

            $delay = [Math]::Min(5 * $stalledAttempts + 5, 30)
            Write-Warn ("Connection interrupted (curl code {0}; {1:N1} MB saved). Auto-resuming in {2}s (attempt {3}/{4})..." -f $rc, ($curSize / 1MB), $delay, ($attempt + 1), $maxAttempts)
            Start-Sleep -Seconds $delay
        }
        return
    }
    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing
    } finally {
        $ProgressPreference = $oldProgress
    }
}

function Install-WingetPackage {
    param(
        [Parameter(Mandatory = $true)][string]$PackageId,
        [string]$OverrideArgs = '',
        [string]$DisplayName = $PackageId
    )
    if (-not (Test-CommandExists 'winget')) {
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess($DisplayName, "Install via winget ($PackageId)")) {
        return $true
    }
    $wgArgs = @(
        'install', '--id', $PackageId, '-e',
        '--source', 'winget',
        '--accept-package-agreements',
        '--accept-source-agreements',
        '--disable-interactivity'
    )
    if (-not [string]::IsNullOrWhiteSpace($OverrideArgs)) {
        $wgArgs += @('--override', $OverrideArgs)
    }
    Write-Info "Running: winget $($wgArgs -join ' ')"
    & winget @wgArgs
    $code = $LASTEXITCODE
    if ($code -eq 0 -or $code -eq -1978335189 -or $code -eq 3010) {
        if ($code -eq 3010) {
            Write-Warn "$DisplayName reported exit code 3010 (a Windows restart may be needed later)."
        }
        Refresh-SessionPath
        return $true
    }
    Write-Warn "winget returned exit code $code for $DisplayName."
    return $false
}

function Find-DxcExe {
    if ($env:DXC -and (Test-Path -LiteralPath $env:DXC)) {
        return $env:DXC
    }
    $kitsRoot = 'C:\Program Files (x86)\Windows Kits\10\bin'
    if (Test-Path -LiteralPath $kitsRoot) {
        $found = Get-ChildItem -LiteralPath $kitsRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName 'x64\dxc.exe' } |
            Where-Object { Test-Path -LiteralPath $_ } |
            Select-Object -First 1
        if ($found) { return $found }
    }
    $onPath = Get-Command 'dxc.exe' -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    return $null
}

function Find-MsvcToolchain {
    $vswherePaths = @(
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe",
        "$env:ProgramFiles\Microsoft Visual Studio\Installer\vswhere.exe"
    )
    $vswhere = $vswherePaths | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if ($vswhere) {
        $installPath = (Invoke-NativeQuiet { & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath }) -join ''
        if ($installPath -and (Test-Path -LiteralPath $installPath)) {
            return $installPath.Trim()
        }
    }
    return $null
}

function Test-VcRedistInstalled {
    $regPaths = @(
        'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    )
    foreach ($rp in $regPaths) {
        if (Test-Path -LiteralPath $rp) {
            $props = Get-ItemProperty -LiteralPath $rp -ErrorAction SilentlyContinue
            if ($null -ne $props -and $props.Installed -eq 1) {
                return $true
            }
        }
    }
    return $false
}

function Test-GameFolder {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        return @{ Valid = $false; Reason = "Folder does not exist: $Path" }
    }
    $exe = Join-Path $Path 'game_scarlett_master.exe'
    $ttpf = Join-Path $Path 'data\ttdb\graphics\ttdb_graphics.ttpf'
    if (-not (Test-Path -LiteralPath $exe)) {
        return @{ Valid = $false; Reason = "Missing game_scarlett_master.exe in $Path" }
    }
    if (-not (Test-Path -LiteralPath $ttpf)) {
        return @{ Valid = $false; Reason = "Missing data\ttdb\graphics\ttdb_graphics.ttpf in $Path" }
    }
    return @{ Valid = $true; Exe = $exe; Ttpf = $ttpf }
}

function Get-BuiltExePath {
    return (Join-Path $script:Config.InstallDir ("target\{0}\darner.exe" -f $script:Config.BuildProfile))
}

function Expand-EncryptedZip {
    param(
        [Parameter(Mandatory = $true)][string]$ZipPath,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $leaf = Split-Path -Leaf $ZipPath
    $sevenZip = Find-SevenZipExe
    if (-not $sevenZip) {
        Write-Info "Encrypted archive '$leaf' detected — installing 7-Zip via winget to extract it cleanly..."
        $null = Install-WingetPackage -PackageId '7zip.7zip' -DisplayName '7-Zip'
        $sevenZip = Find-SevenZipExe
    }
    if (-not $sevenZip) {
        throw "Archive '$leaf' is password-protected and 7-Zip (7z.exe) is not installed. Install 7-Zip or extract '$leaf' manually into '$Destination'."
    }

    # Try password inferred from filename pattern like "early_xmas - thankyoucyberleek.zip" first.
    $autoPasswords = New-Object System.Collections.Generic.List[string]
    if ($leaf -match '\s-\s([^\.]+)\.zip$') {
        $candidate = $Matches[1].Trim()
        if ($candidate) { $autoPasswords.Add($candidate) | Out-Null }
    }

    foreach ($pw in $autoPasswords) {
        Write-Info "Extracting password-protected $leaf -> $Destination (using 7-Zip)..."
        $null = Invoke-NativeMerged { & $sevenZip x -y "-p$pw" "-o$Destination" $ZipPath }
        if ($LASTEXITCODE -eq 0) { return }
    }

    if ($NonInteractive) {
        throw "Archive '$leaf' is password-protected and automatic password extraction failed in -NonInteractive mode."
    }

    for ($try = 1; $try -le 3; $try++) {
        $pw = Read-Host "  Enter password for $leaf (attempt $try/3)"
        if ([string]::IsNullOrWhiteSpace($pw)) { continue }
        $null = Invoke-NativeMerged { & $sevenZip x -y "-p$pw" "-o$Destination" $ZipPath }
        if ($LASTEXITCODE -eq 0) { return }
        Write-Warn "Wrong password or extraction error for $leaf (7z exit code $LASTEXITCODE)."
    }
    throw "Failed to extract password-protected archive '$leaf' after 3 attempts."
}

function Expand-ZipFast {
    param(
        [Parameter(Mandatory = $true)][string]$ZipPath,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    if (-not (Test-ZipHasEocd -Path $ZipPath)) {
        $szGb = if (Test-Path -LiteralPath $ZipPath) { (Get-Item -LiteralPath $ZipPath).Length / 1GB } else { 0 }
        throw ("Archive '{0}' ({1:N1} GB) is incomplete or truncated. Run option [2] or [5] and paste its URL to resume the download before extracting." -f (Split-Path -Leaf $ZipPath), $szGb)
    }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null

    if (Test-ZipIsEncrypted -Path $ZipPath) {
        Expand-EncryptedZip -ZipPath $ZipPath -Destination $Destination
        return
    }

    if (Test-CommandExists 'tar.exe') {
        $leaf = Split-Path -Leaf $ZipPath
        $zipBytes = (Get-Item -LiteralPath $ZipPath).Length
        $zipGb = $zipBytes / 1GB
        Write-Info ("Extracting {0} ({1:N1} GB) -> {2} (using tar.exe)..." -f $leaf, $zipGb, $Destination)

        # For large archives (>= 1 GB), run tar.exe asynchronously and print a live GB/elapsed progress line
        # using O(1) drive free-space delta so it never looks frozen.
        if ($zipGb -ge 1.0) {
            $driveRoot = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($Destination))
            $startFree = try { (New-Object System.IO.DriveInfo($driveRoot)).AvailableFreeSpace } catch { [int64]-1 }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $argLine = ('-xf "{0}" -C "{1}"' -f $ZipPath, $Destination)
            $proc = Start-Process -FilePath 'tar.exe' -ArgumentList $argLine -NoNewWindow -PassThru
            while (-not $proc.HasExited) {
                Start-Sleep -Seconds 3
                $elapsed = $sw.Elapsed
                $timeStr = '{0:00}m {1:02}s' -f [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds
                if ($startFree -gt 0) {
                    $nowFree = try { (New-Object System.IO.DriveInfo($driveRoot)).AvailableFreeSpace } catch { $startFree }
                    $writtenBytes = [Math]::Max([int64]0, $startFree - $nowFree)
                    $writtenGb = $writtenBytes / 1GB
                    $pct = [Math]::Min(99, [int](($writtenBytes / [Math]::Max(1.0, [double]$zipBytes)) * 100.0))
                    Write-Host ("`r  [..] Extracting {0}: ~{1:N1} / {2:N1} GB ({3}%) - {4} elapsed   " -f $leaf, $writtenGb, $zipGb, $pct, $timeStr) -NoNewline -ForegroundColor Gray
                } else {
                    Write-Host ("`r  [..] Extracting {0} - {1} elapsed...   " -f $leaf, $timeStr) -NoNewline -ForegroundColor Gray
                }
            }
            $sw.Stop()
            Write-Host ''
            if ($proc.ExitCode -eq 0) { return }
            throw ("tar.exe failed extracting '{0}' (exit code {1}). Check free disk space or re-run option [5] to verify/resume the download." -f $leaf, $proc.ExitCode)
        }

        & tar.exe -xf $ZipPath -C $Destination
        if ($LASTEXITCODE -eq 0) { return }
        throw ("tar.exe failed extracting '{0}' (exit code {1}). Check free disk space or re-run option [5] to verify/resume the download." -f $leaf, $LASTEXITCODE)
    }
    Write-Info "Extracting $(Split-Path -Leaf $ZipPath) -> $Destination (using Expand-Archive)..."
    Expand-Archive -LiteralPath $ZipPath -DestinationPath $Destination -Force
}

function Unwrap-SingleSubfolder {
    param([Parameter(Mandatory = $true)][string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder)) { return }
    # Already flat if any primary game marker is at the root.
    if ((Test-Path -LiteralPath (Join-Path $Folder 'data\ttdb\graphics\ttdb_graphics.ttpf')) -or
        (Test-Path -LiteralPath (Join-Path $Folder 'game_scarlett_master.exe'))) {
        return
    }

    # Search child folders (up to 2 levels deep) for the actual game root, even if extra files exist alongside it.
    $candidateDirs = New-Object System.Collections.Generic.List[string]
    foreach ($d1 in @(Get-ChildItem -LiteralPath $Folder -Directory -Force -ErrorAction SilentlyContinue)) {
        $candidateDirs.Add($d1.FullName) | Out-Null
        foreach ($d2 in @(Get-ChildItem -LiteralPath $d1.FullName -Directory -Force -ErrorAction SilentlyContinue)) {
            $candidateDirs.Add($d2.FullName) | Out-Null
        }
    }

    $nestedRoot = $null
    foreach ($dir in $candidateDirs) {
        if ((Test-Path -LiteralPath (Join-Path $dir 'data\ttdb\graphics\ttdb_graphics.ttpf')) -or
            (Test-Path -LiteralPath (Join-Path $dir 'game_scarlett_master.exe')) -or
            (Test-Path -LiteralPath (Join-Path $dir 'common.rpf'))) {
            $nestedRoot = $dir
            break
        }
    }

    if ($nestedRoot) {
        $rel = $nestedRoot.Substring($Folder.Length).TrimStart('\')
        Write-Info "Flattening nested game folder $rel\ into $Folder ..."
        Get-ChildItem -LiteralPath $nestedRoot -Force | ForEach-Object {
            $destItem = Join-Path $Folder $_.Name
            if (Test-Path -LiteralPath $destItem) {
                Remove-Item -LiteralPath $destItem -Recurse -Force -ErrorAction SilentlyContinue
            }
            Move-Item -LiteralPath $_.FullName -Destination $Folder -Force
        }
        # Clean up empty parent dirs left behind inside $Folder.
        $cur = $nestedRoot
        while ($cur -and ($cur.TrimEnd('\') -ne $Folder.TrimEnd('\'))) {
            $remaining = @(Get-ChildItem -LiteralPath $cur -Force -ErrorAction SilentlyContinue)
            if ($remaining.Count -eq 0) {
                Remove-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
            }
            $cur = Split-Path -Parent $cur
        }
    }
}

function Copy-ExtractedTree {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$DestinationDir
    )
    $src = $SourceDir
    $topEntries = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction SilentlyContinue)
    if ($topEntries.Count -eq 1 -and $topEntries[0].PSIsContainer) {
        $src = $topEntries[0].FullName
    }
    New-Item -ItemType Directory -Force -Path $DestinationDir | Out-Null
    Get-ChildItem -LiteralPath $src -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $DestinationDir -Recurse -Force
    }
}

# ===========================================================================
# Preflight & GPU Detection
# ===========================================================================

function Invoke-SystemPreflight {
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'Darner requires 64-bit Windows 10 or Windows 11.'
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-Ok ("OS: {0} (Build {1}, x64)" -f $os.Caption.Trim(), $os.BuildNumber)

    if (Test-IsAdmin) {
        Write-Ok 'Running with Administrator privileges.'
    } else {
        Write-Info 'Running as standard user (UAC prompt will appear if installers or nv-profile need elevation).'
    }

    if (Test-CommandExists 'winget') {
        Write-Ok 'winget is available.'
    } else {
        Write-Warn 'winget not found; will fall back to direct downloads where supported.'
    }

    $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -and $_.Name -notmatch 'Microsoft Basic Display|Virtual|Parsec' })
    $script:HasNvidia = $false
    $script:HasAmd = $false
    $script:HasIntel = $false
    $script:IsLaptopGpu = $false

    foreach ($gpu in $gpus) {
        Write-Info ("GPU: {0} (Driver {1})" -f $gpu.Name, $gpu.DriverVersion)
        if ($gpu.Name -match 'NVIDIA|GeForce|RTX|Quadro') { $script:HasNvidia = $true }
        if ($gpu.Name -match 'AMD|Radeon') { $script:HasAmd = $true }
        if ($gpu.Name -match 'Intel') { $script:HasIntel = $true }
        if ($gpu.Name -match 'Laptop|Mobile|Max-Q') { $script:IsLaptopGpu = $true }
    }
    if ($gpus.Count -eq 0) {
        Write-Warn 'No display adapter detected via WMI. Darner requires a GPU with DirectX Raytracing (DXR) Tier 1.1.'
    } elseif ($gpus.Count -gt 1) {
        Write-Info 'Multiple GPUs detected. Make sure your monitor is plugged into your dedicated GPU (or pick it in F1 > Picture > GPU).'
    }

    try {
        $rootDrive = ([System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($script:Config.InstallDir))).TrimEnd('\')
        $driveInfo = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='{0}'" -f $rootDrive) -ErrorAction SilentlyContinue
        if ($driveInfo) {
            $freeGB = [math]::Round($driveInfo.FreeSpace / 1GB, 1)
            if ($freeGB -lt 15) {
                Write-Warn "Only $freeGB GB free on $rootDrive. Building Darner + VS Build Tools + shader cache needs ~15+ GB."
            } else {
                Write-Ok "Free space on ${rootDrive}: $freeGB GB"
            }
        }
    } catch { }

    # Auto-detect local darner.exe beside this script if not already set.
    if ([string]::IsNullOrWhiteSpace($script:Config.LocalDarnerExe)) {
        $besideScript = Join-Path $PSScriptRoot 'darner.exe'
        if (Test-Path -LiteralPath $besideScript) {
            $script:Config.LocalDarnerExe = $besideScript
            Write-Ok "Found local darner.exe beside this script: $besideScript"
        }
    } elseif (-not (Test-Path -LiteralPath $script:Config.LocalDarnerExe)) {
        $script:Config.LocalDarnerExe = ''
    }
}

# ===========================================================================
# Module: GitHub Self-Update
# ===========================================================================

function Invoke-SelfUpdate {
    param([switch]$Quiet)
    if ($SkipSelfUpdate) {
        return $false
    }
    $baseUrl = $script:Config.ScriptRepo
    if ([string]::IsNullOrWhiteSpace($baseUrl)) {
        return $false
    }
    $baseUrl = $baseUrl.TrimEnd('/')
    $remotePs1Url = "$baseUrl/setup-darner.ps1"
    $remoteCmdUrl = "$baseUrl/Darner.cmd"

    if ($WhatIfPreference) {
        if (-not $Quiet) {
            $null = $PSCmdlet.ShouldProcess($remotePs1Url, 'Check GitHub for newer setup-darner.ps1')
        }
        return $false
    }

    try {
        New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
        $tmpPs1 = Join-Path $script:TempDir 'setup-darner.remote.ps1'
        if (-not $Quiet) {
            Write-Info "Checking GitHub for manager updates..."
        }
        Invoke-DownloadFile -Url $remotePs1Url -Destination $tmpPs1

        $localHash = (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
        $remoteHash = (Get-FileHash -LiteralPath $tmpPs1 -Algorithm SHA256).Hash
        if ($localHash -eq $remoteHash) {
            if (-not $Quiet) {
                Write-Ok "Darner Manager is up to date (v$ScriptVersion)."
            }
            return $false
        }

        # Validate downloaded script parses cleanly before overwriting.
        $tokens = $null
        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($tmpPs1, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors -and $parseErrors.Count -gt 0) {
            Write-Warn 'Downloaded setup-darner.ps1 failed syntax validation; skipping automatic update.'
            return $false
        }

        Copy-Item -LiteralPath $tmpPs1 -Destination $PSCommandPath -Force
        $managedPs1 = Join-Path $ManagerDir 'setup-darner.ps1'
        if ((Test-Path -LiteralPath $ManagerDir) -and ($managedPs1 -ne $PSCommandPath)) {
            Copy-Item -LiteralPath $tmpPs1 -Destination $managedPs1 -Force
        }
        try {
            $tmpCmd = Join-Path $script:TempDir 'Darner.remote.cmd'
            Invoke-DownloadFile -Url $remoteCmdUrl -Destination $tmpCmd
            $localCmd = Join-Path $PSScriptRoot 'Darner.cmd'
            if (Test-Path -LiteralPath $localCmd) {
                Copy-Item -LiteralPath $tmpCmd -Destination $localCmd -Force
            }
            $managedCmd = Join-Path $ManagerDir 'darner.cmd'
            if (Test-Path -LiteralPath $managedCmd) {
                Copy-Item -LiteralPath $tmpCmd -Destination $managedCmd -Force
            }
        } catch { }

        Write-Ok 'Updated Darner Manager automatically from GitHub — restarting with the new version...'
        return $true
    } catch {
        if (-not $Quiet) {
            Write-Info ("Offline or GitHub unreachable ({0}); continuing with local version." -f $_.Exception.Message)
        }
        return $false
    }
}

function Invoke-RelaunchSelf {
    $relaunchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Action', $Action, '-SkipSelfUpdate')
    if (-not [string]::IsNullOrWhiteSpace($InstallDir))      { $relaunchArgs += @('-InstallDir', $InstallDir) }
    if (-not [string]::IsNullOrWhiteSpace($GameDir))         { $relaunchArgs += @('-GameDir', $GameDir) }
    if ($PSBoundParameters.ContainsKey('DownloadsDir'))       { $relaunchArgs += @('-DownloadsDir', $DownloadsDir) }
    if (-not [string]::IsNullOrWhiteSpace($GameZipUrl))      { $relaunchArgs += @('-GameZipUrl', $GameZipUrl) }
    if (-not [string]::IsNullOrWhiteSpace($CompanionZipUrl)) { $relaunchArgs += @('-CompanionZipUrl', $CompanionZipUrl) }
    if ($PSBoundParameters.ContainsKey('RepoUrl'))            { $relaunchArgs += @('-RepoUrl', $RepoUrl) }
    if (-not [string]::IsNullOrWhiteSpace($Branch))          { $relaunchArgs += @('-Branch', $Branch) }
    if (-not [string]::IsNullOrWhiteSpace($BuildProfile))    { $relaunchArgs += @('-BuildProfile', $BuildProfile) }
    if (-not [string]::IsNullOrWhiteSpace($LocalDarnerExe))  { $relaunchArgs += @('-LocalDarnerExe', $LocalDarnerExe) }
    if (-not [string]::IsNullOrWhiteSpace($ScriptRepo))      { $relaunchArgs += @('-ScriptRepo', $ScriptRepo) }
    if (-not [string]::IsNullOrWhiteSpace($Console))         { $relaunchArgs += @('-Console', $Console) }
    if ($KeepZips)        { $relaunchArgs += '-KeepZips' }
    if ($RunTests)        { $relaunchArgs += '-RunTests' }
    if ($SkipExtract)     { $relaunchArgs += '-SkipExtract' }
    if ($SkipDriverCheck) { $relaunchArgs += '-SkipDriverCheck' }
    if ($SkipPrereqs)     { $relaunchArgs += '-SkipPrereqs' }
    if ($SkipBuild)       { $relaunchArgs += '-SkipBuild' }
    if ($SkipUpscalers)   { $relaunchArgs += '-SkipUpscalers' }
    if ($SkipNvProfile)   { $relaunchArgs += '-SkipNvProfile' }
    if ($SkipPathInstall) { $relaunchArgs += '-SkipPathInstall' }
    if ($PauseOnExit)     { $relaunchArgs += '-PauseOnExit' }
    if ($NonInteractive)  { $relaunchArgs += '-NonInteractive' }
    if ($WhatIfPreference){ $relaunchArgs += '-WhatIf' }
    & powershell.exe @relaunchArgs
    exit $LASTEXITCODE
}

# ===========================================================================
# Module: NVIDIA Driver Check & Update
# ===========================================================================

function Get-InstalledNvidiaDriverVersion {
    # Prefer nvidia-smi because it reports the exact GeForce version (e.g. 621.24).
    if (Test-CommandExists 'nvidia-smi') {
        try {
            $smiOut = (Invoke-NativeQuiet { & nvidia-smi --query-gpu=driver_version --format=csv,noheader } | Select-Object -First 1)
            if ($smiOut -and ($smiOut.Trim() -match '^\d+\.\d+')) {
                return $smiOut.Trim()
            }
        } catch { }
    }
    # Fallback: convert WDDM version (e.g. 32.0.16.2124 -> 621.24).
    $nvGpu = Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX|Quadro' } |
        Select-Object -First 1
    if ($nvGpu -and $nvGpu.DriverVersion) {
        $parts = $nvGpu.DriverVersion.Split('.')
        if ($parts.Count -eq 4) {
            $raw = $parts[2].Substring($parts[2].Length - 1) + $parts[3]
            if ($raw.Length -eq 5) {
                return ($raw.Substring(0, 3) + '.' + $raw.Substring(3, 2))
            }
        }
    }
    return $null
}

function Invoke-NvidiaDriverCheck {
    if ($SkipDriverCheck) {
        Write-Info 'NVIDIA driver check skipped (-SkipDriverCheck).'
        return
    }
    if (-not $script:HasNvidia) {
        # Re-detect quickly if called standalone (e.g. `-Action driver`).
        $nvCheck = Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX|Quadro' } |
            Select-Object -First 1
        if ($nvCheck) {
            $script:HasNvidia = $true
            if ($nvCheck.Name -match 'Laptop|Mobile|Max-Q') { $script:IsLaptopGpu = $true }
        } else {
            Write-Info 'No NVIDIA GPU detected; skipping NVIDIA driver check.'
            return
        }
    }

    $installedStr = Get-InstalledNvidiaDriverVersion
    if ($installedStr) {
        Write-Info "Installed NVIDIA GeForce driver: $installedStr"
    } else {
        Write-Warn 'Could not read current NVIDIA driver version (driver may not be installed yet).'
    }

    # Query NVIDIA's official WHQL GeForce Game Ready Driver API (psid 131 = RTX 50 desktop, 132 = laptop).
    $psid = if ($script:IsLaptopGpu) { 132 } else { 131 }
    $apiUrl = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=$psid&osID=57&dch=1&isWHQL=1&dltype=-1&sort1=0&numberOfResults=1"

    try {
        Write-Info 'Checking NVIDIA for the latest GeForce Game Ready Driver...'
        $resp = Invoke-RestMethod -Uri $apiUrl -TimeoutSec 15
        if (-not $resp -or $resp.Success -ne '1' -or -not $resp.IDS -or $resp.IDS.Count -eq 0) {
            Write-Warn 'NVIDIA driver lookup returned no results; skipping driver update.'
            return
        }
        $info = $resp.IDS[0].downloadInfo
        $latestStr = [string]$info.Version
        $downloadUrl = [string]$info.DownloadURL
        $sizeLabel = [string]$info.DownloadURLFileSize

        Write-Info ("Latest WHQL GeForce Game Ready Driver: {0} ({1})" -f $latestStr, $sizeLabel)

        $needsUpdate = $true
        if ($installedStr) {
            try {
                if ([version]$installedStr -ge [version]$latestStr) {
                    $needsUpdate = $false
                }
            } catch {
                if ($installedStr -eq $latestStr) { $needsUpdate = $false }
            }
        }

        if (-not $needsUpdate) {
            Write-Ok "NVIDIA driver is up to date ($installedStr)."
            return
        }

        Write-Warn ("NVIDIA driver update available: {0} -> {1}" -f $(if ($installedStr) { $installedStr } else { 'none' }), $latestStr)
        $shouldInstall = $true
        if (-not $NonInteractive -and -not $WhatIfPreference) {
            $ans = Read-Host "Download and install NVIDIA Game Ready Driver $latestStr ($sizeLabel) now? [Y/n]"
            if ($ans -match '^[nN]') {
                $shouldInstall = $false
                Write-Info 'Skipped NVIDIA driver update by user choice.'
            }
        }

        if ($shouldInstall -and $PSCmdlet.ShouldProcess("NVIDIA Driver $latestStr", "Download from NVIDIA and run installer ($downloadUrl)")) {
            New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
            $driverExe = Join-Path $script:TempDir ("nvidia-driver-{0}.exe" -f $latestStr)
            Write-Info "Downloading NVIDIA Driver $latestStr ($sizeLabel) — this may take a minute..."
            Invoke-DownloadFile -Url $downloadUrl -Destination $driverExe
            Write-Info 'Launching NVIDIA Driver installer (your screen may briefly flicker)...'
            # Run with /passive or standard UI if interactive so user sees progress; -s -noreboot if NonInteractive.
            if ($NonInteractive) {
                $proc = Start-Process -FilePath $driverExe -ArgumentList '-s', '-noreboot' -Verb RunAs -Wait -PassThru
            } else {
                $proc = Start-Process -FilePath $driverExe -ArgumentList '-noreboot' -Verb RunAs -Wait -PassThru
            }
            if ($proc.ExitCode -eq 0) {
                Write-Ok "NVIDIA Driver $latestStr installed."
            } elseif ($proc.ExitCode -eq 1 -or $proc.ExitCode -eq 3010) {
                Write-Ok "NVIDIA Driver $latestStr installed (a Windows restart is recommended after setup finishes)."
            } else {
                Write-Warn "NVIDIA installer exited with code $($proc.ExitCode)."
            }
            Remove-Item -LiteralPath $driverExe -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Warn ("Could not check/update NVIDIA driver: {0}" -f $_.Exception.Message)
    }
}

# ===========================================================================
# Module: Resumable Game Archive Downloader
# ===========================================================================

function Get-FileNameFromUrl {
    param([Parameter(Mandatory = $true)][string]$Url)
    try {
        $uri = [System.Uri]$Url
        $leaf = [System.IO.Path]::GetFileName($uri.AbsolutePath)
        if (-not [string]::IsNullOrWhiteSpace($leaf)) {
            return [System.Uri]::UnescapeDataString($leaf)
        }
    } catch { }
    return 'download.zip'
}

function Invoke-DownloadGameArchives {
    param([switch]$Standalone)
    if ($Standalone) {
        Write-Banner 'Download Game Archives'
    }

    New-Item -ItemType Directory -Force -Path $DownloadsDir | Out-Null

    # Collect URLs from CLI params, optional local urls.txt, or interactive prompt.
    $urls = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($GameZipUrl))      { $urls.Add($GameZipUrl.Trim()) | Out-Null }
    if (-not [string]::IsNullOrWhiteSpace($CompanionZipUrl)) { $urls.Add($CompanionZipUrl.Trim()) | Out-Null }

    if ($urls.Count -eq 0) {
        $urlFiles = @(
            (Join-Path $PSScriptRoot 'urls.txt'),
            (Join-Path $ManagerDir 'urls.txt'),
            (Join-Path $DownloadsDir 'urls.txt')
        )
        $foundUrlFile = $urlFiles | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($foundUrlFile) {
            Write-Info "Reading download URLs from $foundUrlFile ..."
            Get-Content -LiteralPath $foundUrlFile -ErrorAction SilentlyContinue | ForEach-Object {
                $line = $_.Trim()
                if ($line -and -not $line.StartsWith('#') -and ($line -match '^https?://')) {
                    $urls.Add($line) | Out-Null
                }
            }
        }
    }

    if ($urls.Count -eq 0 -and -not $NonInteractive -and -not $WhatIfPreference) {
        $shouldPrompt = $Standalone
        if (-not $shouldPrompt -and -not $SkipExtract) {
            # During Install: if the game isn't unpacked yet and zips aren't in Downloads, prompt to paste URLs.
            $candidateGameDir = if (-not [string]::IsNullOrWhiteSpace($script:Config.GameDir)) { $script:Config.GameDir } else { Join-Path $DownloadsDir 'GTA6.Xbox.v1.0.2.1-CYBERLEEK' }
            $alreadyUnpacked = (Test-GameFolder -Path $candidateGameDir).Valid
            $baseZipPath = Join-Path $DownloadsDir 'GTA6.Xbox.v1.0.2.1-CYBERLEEK.zip'
            $compZipPath = @(
                (Join-Path $DownloadsDir 'early_xmas - thankyoucyberleek.zip'),
                (Join-Path $DownloadsDir 'early_xmas%20-%20thankyoucyberleek.zip')
            ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

            $hasBaseZip = Test-Path -LiteralPath $baseZipPath
            $baseZipComplete = $hasBaseZip -and (Test-ZipHasEocd -Path $baseZipPath)
            $hasCompZip = $null -ne $compZipPath
            $compZipComplete = $hasCompZip -and (Test-ZipHasEocd -Path $compZipPath)

            if (-not $alreadyUnpacked -and (-not $baseZipComplete -or -not $compZipComplete)) {
                $shouldPrompt = $true
                if ($hasBaseZip -and -not $baseZipComplete) {
                    $gb = (Get-Item -LiteralPath $baseZipPath).Length / 1GB
                    Write-Warn ("Found incomplete download GTA6.Xbox.v1.0.2.1-CYBERLEEK.zip ({0:N1} GB) — paste its URL below to resume." -f $gb)
                } elseif ($hasCompZip -and -not $compZipComplete) {
                    Write-Warn 'Found incomplete companion archive — paste its URL below to resume.'
                } else {
                    Write-Info "Game archives not all found in $DownloadsDir yet."
                }
            }
        }
        if ($shouldPrompt) {
            Write-Host '  Paste the download URLs one by one to download into your Downloads folder.' -ForegroundColor Gray
            Write-Host '  (Press Enter on a blank line when done, or to skip.)' -ForegroundColor Gray
            while ($true) {
                $u = Read-Host '  Archive URL (or Enter to finish)'
                if ([string]::IsNullOrWhiteSpace($u)) { break }
                $cleaned = $u.Trim().Trim('"')
                if ($cleaned -match '^https?://') {
                    $urls.Add($cleaned) | Out-Null
                } else {
                    Write-Warn "Skipping invalid URL: $cleaned"
                }
            }
        }
    }

    if ($urls.Count -eq 0) {
        if ($Standalone) {
            Write-Info 'No URLs provided.'
        }
        return
    }

    foreach ($url in $urls) {
        $fileName = Get-FileNameFromUrl -Url $url
        $destPath = Join-Path $DownloadsDir $fileName
        if ($PSCmdlet.ShouldProcess($destPath, "Download $url (resumable)")) {
            Write-Info "Downloading $fileName -> $destPath ..."
            Invoke-DownloadFile -Url $url -Destination $destPath -Resumable
            if (Test-Path -LiteralPath $destPath) {
                $sz = (Get-Item -LiteralPath $destPath).Length
                Write-Ok ("Downloaded {0} ({1:N1} MB)" -f $fileName, ($sz / 1MB))
            }
        }
    }
}

# ===========================================================================
# Module: Game Archive Extraction (+ Auto-Delete Verified Zips)
# ===========================================================================

function Invoke-ExtractGameArchives {
    $defaultGameDir = Join-Path $DownloadsDir 'GTA6.Xbox.v1.0.2.1-CYBERLEEK'
    $gameZip = Join-Path $DownloadsDir 'GTA6.Xbox.v1.0.2.1-CYBERLEEK.zip'
    $companionZipCandidates = @(
        (Join-Path $DownloadsDir 'early_xmas - thankyoucyberleek.zip'),
        (Join-Path $DownloadsDir 'early_xmas%20-%20thankyoucyberleek.zip')
    )
    $companionZip = $companionZipCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

    if ([string]::IsNullOrWhiteSpace($script:Config.GameDir)) {
        if ((Test-Path -LiteralPath $defaultGameDir) -or (Test-Path -LiteralPath $gameZip) -or $companionZip) {
            $script:Config.GameDir = $defaultGameDir
            Write-Info "Using game folder: $($script:Config.GameDir)"
        } elseif (-not $NonInteractive) {
            $inputGame = Read-Host 'Optional: path to your unpacked game folder containing game_scarlett_master.exe (press Enter to skip)'
            if (-not [string]::IsNullOrWhiteSpace($inputGame)) {
                $script:Config.GameDir = $inputGame.Trim().Trim('"')
            }
        }
    }

    if ($SkipExtract) {
        Write-Info 'Archive extraction skipped (-SkipExtract).'
        return
    }
    $targetGameDir = $script:Config.GameDir
    if ([string]::IsNullOrWhiteSpace($targetGameDir)) {
        Write-Info "No game folder specified and no archives found in $DownloadsDir."
        return
    }

    # 1. Base game archive
    $ttpfPath = Join-Path $targetGameDir 'data\ttdb\graphics\ttdb_graphics.ttpf'
    if (Test-Path -LiteralPath $ttpfPath) {
        Write-Ok "Base game data already present in $targetGameDir"
    } elseif (Test-Path -LiteralPath $gameZip) {
        if ($PSCmdlet.ShouldProcess($gameZip, "Extract base game archive into $targetGameDir")) {
            Expand-ZipFast -ZipPath $gameZip -Destination $targetGameDir
            Unwrap-SingleSubfolder -Folder $targetGameDir
            if (Test-Path -LiteralPath $ttpfPath) {
                Write-Ok "Extracted and verified base game archive into $targetGameDir"
                if (-not $KeepZips) {
                    if ($PSCmdlet.ShouldProcess($gameZip, 'Delete verified base game zip archive')) {
                        Remove-Item -LiteralPath $gameZip -Force
                        Write-Ok "Deleted $(Split-Path -Leaf $gameZip) to free disk space."
                    }
                }
            } else {
                Write-Warn "Extracted $gameZip, but data\ttdb\graphics\ttdb_graphics.ttpf was not found — keeping zip for safety."
            }
        }
    } else {
        Write-Info "Base game zip not found at $gameZip."
    }

    # 2. Companion archive (early_xmas - thankyoucyberleek.zip)
    $gameExePath = Join-Path $targetGameDir 'game_scarlett_master.exe'
    if (Test-Path -LiteralPath $gameExePath) {
        Write-Ok "game_scarlett_master.exe already present in $targetGameDir"
    } elseif ($companionZip) {
        if ($PSCmdlet.ShouldProcess($companionZip, "Extract companion archive and merge into $targetGameDir")) {
            $stageDir = Join-Path $script:TempDir 'companion-extract'
            New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
            Expand-ZipFast -ZipPath $companionZip -Destination $stageDir
            Copy-ExtractedTree -SourceDir $stageDir -DestinationDir $targetGameDir

            if (Test-Path -LiteralPath $gameExePath) {
                Write-Ok "Extracted and verified $(Split-Path -Leaf $companionZip) into $targetGameDir"
                if (-not $KeepZips) {
                    if ($PSCmdlet.ShouldProcess($companionZip, 'Delete verified companion zip archive')) {
                        Remove-Item -LiteralPath $companionZip -Force
                        Write-Ok "Deleted $(Split-Path -Leaf $companionZip) to free disk space."
                    }
                }
            } else {
                Write-Warn "Extracted $companionZip, but game_scarlett_master.exe was not found — keeping zip for safety."
            }

            if ([string]::IsNullOrWhiteSpace($script:Config.LocalDarnerExe)) {
                $foundDarner = Get-ChildItem -LiteralPath $targetGameDir -Filter 'darner.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($foundDarner) {
                    $script:Config.LocalDarnerExe = $foundDarner.FullName
                    Write-Ok "Found local darner.exe from companion archive: $($foundDarner.FullName)"
                }
            }
        }
    } else {
        Write-Info "Companion zip not found in $DownloadsDir (looked for 'early_xmas - thankyoucyberleek.zip')."
    }
}

# ===========================================================================
# Module: Build Prerequisites
# ===========================================================================

function Invoke-InstallPrerequisites {
    if ($SkipPrereqs) {
        Write-Info 'Prerequisites installation skipped (-SkipPrereqs).'
        return
    }

    # Visual C++ 2015-2022 x64 Redistributable
    if (Test-VcRedistInstalled) {
        Write-Ok 'Visual C++ 2015-2022 x64 Redistributable is already installed.'
    } else {
        $installed = Install-WingetPackage -PackageId 'Microsoft.VCRedist.2015+.x64' -DisplayName 'Visual C++ 2015-2022 x64 Redistributable'
        if (-not $installed) {
            if ($PSCmdlet.ShouldProcess('vc_redist.x64.exe', 'Download and install Visual C++ 2015-2022 x64 Redistributable')) {
                New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
                $vcInstaller = Join-Path $script:TempDir 'vc_redist.x64.exe'
                Write-Info 'Downloading vc_redist.x64.exe from Microsoft...'
                Invoke-DownloadFile -Url 'https://aka.ms/vs/17/release/vc_redist.x64.exe' -Destination $vcInstaller
                $proc = Start-Process -FilePath $vcInstaller -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
                if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010 -and $proc.ExitCode -ne 1638) {
                    throw "vc_redist.x64.exe failed with exit code $($proc.ExitCode)."
                }
            }
        }
        Write-Ok 'Visual C++ 2015-2022 x64 Redistributable ready.'
    }

    # Git for Windows
    if (Test-CommandExists 'git') {
        Write-Ok ("Git already installed ({0})." -f ((& git --version) -join ''))
    } else {
        $installed = Install-WingetPackage -PackageId 'Git.Git' -DisplayName 'Git for Windows'
        if (-not $installed -and -not $WhatIfPreference) {
            throw 'Failed to install Git. Install Git for Windows from https://git-scm.com/download/win and re-run.'
        }
        if (Test-CommandExists 'git') {
            Write-Ok ("Git installed ({0})." -f ((& git --version) -join ''))
        }
    }

    # Visual Studio 2022 C++ Build Tools + Windows SDK (cl.exe & dxc.exe)
    $msvc = Find-MsvcToolchain
    $dxc = Find-DxcExe
    if ($msvc -and $dxc) {
        Write-Ok "MSVC C++ Build Tools found: $msvc"
        Write-Ok "Windows SDK dxc.exe found: $dxc"
    } else {
        if (-not $msvc) { Write-Info 'MSVC C++ Build Tools not found.' }
        if (-not $dxc)  { Write-Info 'Windows SDK dxc.exe not found.' }

        $vsOverride = '--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended'
        Write-Info 'Installing Visual Studio 2022 C++ Build Tools + Windows SDK (~2-3 GB download, 5-12 min with no progress bar — please wait)...'
        $installed = Install-WingetPackage -PackageId 'Microsoft.VisualStudio.2022.BuildTools' -OverrideArgs $vsOverride -DisplayName 'Visual Studio 2022 C++ Build Tools'
        if (-not $installed) {
            if ($PSCmdlet.ShouldProcess('vs_BuildTools.exe', 'Download and install Visual Studio 2022 C++ Build Tools + Windows SDK')) {
                New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
                $vsBoot = Join-Path $script:TempDir 'vs_BuildTools.exe'
                Write-Info 'Downloading Visual Studio 2022 Build Tools bootstrapper...'
                Invoke-DownloadFile -Url 'https://aka.ms/vs/17/release/vs_BuildTools.exe' -Destination $vsBoot
                Write-Info 'Installing C++ Build Tools + Windows SDK (this can take 5-10 minutes)...'
                $proc = Start-Process -FilePath $vsBoot -ArgumentList $vsOverride -Wait -PassThru
                if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
                    throw "Visual Studio Build Tools installer failed with exit code $($proc.ExitCode)."
                }
                if ($proc.ExitCode -eq 3010) {
                    Write-Warn 'VS Build Tools requested a restart (exit code 3010). If cargo build fails, restart Windows and run `darner compile`.'
                }
            }
        }
        Refresh-SessionPath
        if (-not $WhatIfPreference) {
            $msvc = Find-MsvcToolchain
            $dxc = Find-DxcExe
            if ($msvc) { Write-Ok "MSVC C++ Build Tools ready: $msvc" } else { Write-Warn 'MSVC C++ Build Tools still not detected via vswhere.' }
            if ($dxc)  { Write-Ok "Windows SDK dxc.exe ready: $dxc" }   else { Write-Warn 'dxc.exe not found under Windows Kits.' }
        }
    }

    # Rust toolchain (rustup)
    Refresh-SessionPath
    if (Test-CommandExists 'rustup') {
        $rustcVer = if (Test-CommandExists 'rustc') { (& rustc --version) -join '' } else { 'rustup present' }
        Write-Ok "Rust already installed ($rustcVer)."
    } else {
        if ($PSCmdlet.ShouldProcess('rustup-init.exe', 'Download and install Rust (x86_64-pc-windows-msvc)')) {
            New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
            $rustupExe = Join-Path $script:TempDir 'rustup-init.exe'
            Write-Info 'Downloading rustup-init.exe...'
            Invoke-DownloadFile -Url 'https://win.rustup.rs/x86_64' -Destination $rustupExe
            Write-Info 'Installing Rust (minimal profile, x86_64-pc-windows-msvc)...'
            & $rustupExe -y --default-host x86_64-pc-windows-msvc --default-toolchain stable --profile minimal
            if ($LASTEXITCODE -ne 0) {
                throw "rustup-init.exe failed with exit code $LASTEXITCODE."
            }
        }
        Refresh-SessionPath
        if (Test-CommandExists 'rustc') {
            Write-Ok ("Rust installed ({0})." -f ((& rustc --version) -join ''))
        }
    }
}

# ===========================================================================
# Module: Clone / Sync Darner Repository (Latest Tagged Release by Default)
# ===========================================================================

function Get-LatestReleaseTag {
    param([Parameter(Mandatory = $true)][string]$RepoUrl)
    try {
        $lines = Invoke-NativeQuiet { & git ls-remote --tags --refs $RepoUrl 'v*' }
        if ($LASTEXITCODE -ne 0 -or -not $lines) { return $null }
        $tags = @()
        foreach ($line in $lines) {
            if ($line -match 'refs/tags/(v[^\s]+)$') {
                $tags += $Matches[1]
            }
        }
        if ($tags.Count -eq 0) { return $null }
        # Sort vYYYY.MM.DD.NN tags descending lexicographically (zero-padded segments sort naturally).
        return ($tags | Sort-Object -Descending | Select-Object -First 1)
    } catch {
        return $null
    }
}

function Invoke-SyncRepository {
    $repoDir = $script:Config.InstallDir
    $repoUrl = $script:Config.RepoUrl
    $branch = $script:Config.Branch
    $changed = $true

    $targetTag = $null
    if ([string]::IsNullOrWhiteSpace($branch)) {
        if (Test-CommandExists 'git') {
            $targetTag = Get-LatestReleaseTag -RepoUrl $repoUrl
            if ($targetTag) {
                Write-Info "Latest Darner release tag: $targetTag"
            } else {
                Write-Info 'Could not query remote release tags; will use default branch.'
            }
        }
    }

    if (Test-Path -LiteralPath (Join-Path $repoDir '.git')) {
        Write-Ok "Existing repository found at $repoDir"
        if ($PSCmdlet.ShouldProcess($repoDir, $(if ($targetTag) { "Fetch tags and checkout release $targetTag" } else { 'git pull --ff-only' }))) {
            $dirty = (& git -C $repoDir status --porcelain) -join ''
            if (-not [string]::IsNullOrWhiteSpace($dirty)) {
                Write-Info 'Working tree has local changes; skipping git update.'
            } elseif ($targetTag) {
                $beforeSha = (Invoke-NativeQuiet { & git -C $repoDir rev-parse HEAD }) -join ''
                Write-Info "Fetching tags from $repoUrl ..."
                & git -C $repoDir fetch --tags --force origin
                if ($LASTEXITCODE -ne 0) {
                    Write-Warn 'git fetch --tags failed; keeping current checkout.'
                } else {
                    & git -C $repoDir checkout --detach $targetTag
                    if ($LASTEXITCODE -ne 0) {
                        Write-Warn "git checkout $targetTag failed; keeping current checkout."
                    } else {
                        $afterSha = (Invoke-NativeQuiet { & git -C $repoDir rev-parse HEAD }) -join ''
                        $changed = ($beforeSha -ne $afterSha)
                        if ($changed) {
                            Write-Ok "Updated Darner source to release $targetTag"
                        } else {
                            Write-Ok "Darner source is already on latest release $targetTag"
                        }
                    }
                }
            } else {
                if (-not [string]::IsNullOrWhiteSpace($branch)) {
                    $null = Invoke-NativeQuiet { & git -C $repoDir checkout $branch }
                }
                Write-Info 'Pulling latest Darner changes...'
                & git -C $repoDir pull --ff-only
                if ($LASTEXITCODE -ne 0) {
                    Write-Warn 'git pull --ff-only did not succeed; keeping current checkout.'
                } else {
                    Write-Ok ("HEAD is now at: {0}" -f ((& git -C $repoDir log -1 --format='%h %s') -join ''))
                }
            }
        }
    } else {
        $parentDir = Split-Path -Parent $repoDir
        if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
            if ($PSCmdlet.ShouldProcess($parentDir, 'Create parent directory')) {
                New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
            }
        }
        $cloneTarget = if ($targetTag) { $targetTag } elseif (-not [string]::IsNullOrWhiteSpace($branch)) { $branch } else { '' }
        $cloneDesc = if ($cloneTarget) { "git clone $repoUrl (ref: $cloneTarget)" } else { "git clone $repoUrl" }
        if ($PSCmdlet.ShouldProcess($repoDir, $cloneDesc)) {
            $cloneArgs = @('clone')
            if ($cloneTarget) {
                $cloneArgs += @('--branch', $cloneTarget)
            }
            $cloneArgs += @($repoUrl, $repoDir)
            Write-Info "Cloning $repoUrl -> $repoDir $(if ($cloneTarget) { "($cloneTarget)" }) ..."
            & git @cloneArgs
            if ($LASTEXITCODE -ne 0) {
                throw "git clone failed with exit code $LASTEXITCODE."
            }
            Write-Ok "Cloned Darner $(if ($cloneTarget) { $cloneTarget }) into $repoDir"
        }
    }

    if (-not $SkipPrereqs -and (Test-CommandExists 'rustup') -and (Test-Path -LiteralPath (Join-Path $repoDir 'rust-toolchain.toml'))) {
        if ($PSCmdlet.ShouldProcess($repoDir, 'Ensure pinned Rust toolchain is installed')) {
            Push-Location $repoDir
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                Write-Info 'Ensuring pinned Rust toolchain from rust-toolchain.toml is installed...'
                $activeVer = (& rustc --version) -join ''
                if ($LASTEXITCODE -eq 0 -and $activeVer) {
                    Write-Ok "Repo Rust toolchain active: $activeVer"
                } else {
                    Write-Warn 'Pinned toolchain could not be activated automatically; ensuring stable toolchain.'
                    & rustup toolchain install stable --profile minimal --component rustfmt clippy
                }
            } finally {
                $ErrorActionPreference = $prevEap
                Pop-Location
            }
        }
    }

    return $changed
}

# ===========================================================================
# Module: Runtime Dependencies (Agility SDK, DLSS/FSR, NVIDIA Shader Heap)
# ===========================================================================

function Invoke-ProvisionRuntime {
    $builtExe = Get-BuiltExePath
    $builtDir = Split-Path -Parent $builtExe
    $targetD3D12Dir = Join-Path $builtDir 'D3D12'
    $targetCoreDll = Join-Path $targetD3D12Dir 'D3D12Core.dll'
    $copiedFromLocal = $false

    $localExe = $script:Config.LocalDarnerExe
    if (-not [string]::IsNullOrWhiteSpace($localExe) -and (Test-Path -LiteralPath $localExe)) {
        $localDir = Split-Path -Parent $localExe
        $localD3D12 = Join-Path $localDir 'D3D12'
        if (Test-Path -LiteralPath (Join-Path $localD3D12 'D3D12Core.dll')) {
            if ($PSCmdlet.ShouldProcess($targetD3D12Dir, "Copy Agility SDK D3D12\ from $localD3D12")) {
                New-Item -ItemType Directory -Force -Path $targetD3D12Dir | Out-Null
                Copy-Item -Path (Join-Path $localD3D12 '*') -Destination $targetD3D12Dir -Recurse -Force
                Write-Ok "Copied D3D12\ Agility SDK from $localD3D12"
                $copiedFromLocal = $true
            }
        }
        foreach ($extraFolder in @('dlss', 'fsr')) {
            $srcFolder = Join-Path $localDir $extraFolder
            $dstFolder = Join-Path $builtDir $extraFolder
            if ((Test-Path -LiteralPath $srcFolder) -and -not (Test-Path -LiteralPath $dstFolder)) {
                if ($PSCmdlet.ShouldProcess($dstFolder, "Copy $extraFolder\ from $srcFolder")) {
                    Copy-Item -LiteralPath $srcFolder -Destination $dstFolder -Recurse -Force
                    Write-Ok "Copied $extraFolder\ from $srcFolder"
                }
            }
        }
        $localSdl = Join-Path $localDir 'SDL3.dll'
        if (Test-Path -LiteralPath $localSdl) {
            $dstSdl = Join-Path $builtDir 'SDL3.dll'
            if ($PSCmdlet.ShouldProcess($dstSdl, "Copy SDL3.dll from $localSdl")) {
                New-Item -ItemType Directory -Force -Path $builtDir | Out-Null
                Copy-Item -LiteralPath $localSdl -Destination $dstSdl -Force
                Write-Ok "Copied SDL3.dll from $localSdl"
            }
        }
    }

    if (-not $copiedFromLocal -and -not (Test-Path -LiteralPath $targetCoreDll)) {
        $nugetUrl = "https://www.nuget.org/api/v2/package/Microsoft.Direct3D.D3D12/$AgilityVersion"
        if ($PSCmdlet.ShouldProcess($targetD3D12Dir, "Download Microsoft.Direct3D.D3D12 $AgilityVersion Agility SDK from NuGet")) {
            New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
            $nupkgZip = Join-Path $script:TempDir "Microsoft.Direct3D.D3D12.$AgilityVersion.zip"
            $extractDir = Join-Path $script:TempDir 'agility-sdk'
            Write-Info "Downloading Microsoft.Direct3D.D3D12 $AgilityVersion from NuGet..."
            Invoke-DownloadFile -Url $nugetUrl -Destination $nupkgZip
            Expand-Archive -LiteralPath $nupkgZip -DestinationPath $extractDir -Force

            $binX64 = Join-Path $extractDir 'build\native\bin\x64'
            if (-not (Test-Path -LiteralPath (Join-Path $binX64 'D3D12Core.dll'))) {
                throw "Downloaded NuGet package did not contain build\native\bin\x64\D3D12Core.dll."
            }
            New-Item -ItemType Directory -Force -Path $targetD3D12Dir | Out-Null
            Copy-Item -LiteralPath (Join-Path $binX64 'D3D12Core.dll') -Destination $targetD3D12Dir -Force
            if (Test-Path -LiteralPath (Join-Path $binX64 'd3d12SDKLayers.dll')) {
                Copy-Item -LiteralPath (Join-Path $binX64 'd3d12SDKLayers.dll') -Destination $targetD3D12Dir -Force
            }
            $licenseFile = Join-Path $extractDir 'LICENSE.txt'
            if (Test-Path -LiteralPath $licenseFile) {
                Copy-Item -LiteralPath $licenseFile -Destination (Join-Path $targetD3D12Dir 'microsoft-d3d12-license.txt') -Force
            }
            Write-Ok "Installed DirectX 12 Agility SDK $AgilityVersion into $targetD3D12Dir"
        }
    } elseif (Test-Path -LiteralPath $targetCoreDll) {
        Write-Ok "DirectX 12 Agility SDK already present at $targetD3D12Dir"
    }

    $runnerExe = if (Test-Path -LiteralPath $builtExe) { $builtExe } elseif ($localExe -and (Test-Path -LiteralPath $localExe)) { $localExe } else { $null }

    # Upscalers (DLSS / FSR)
    if ($SkipUpscalers) {
        Write-Info 'Skipping DLSS/FSR download (-SkipUpscalers).'
    } elseif ($runnerExe) {
        $dlssDir = Join-Path $builtDir 'dlss'
        $fsrDir = Join-Path $builtDir 'fsr'

        if ($script:HasNvidia -and -not (Test-Path -LiteralPath (Join-Path $dlssDir 'nvngx_dlss.dll'))) {
            if ($PSCmdlet.ShouldProcess($runnerExe, 'Download NVIDIA DLSS files (darner.exe get-dlss)')) {
                Write-Info 'Fetching NVIDIA DLSS files via darner.exe get-dlss ...'
                Push-Location $builtDir
                try {
                    & $runnerExe get-dlss
                    if ($LASTEXITCODE -eq 0) { Write-Ok 'DLSS files downloaded.' }
                    else { Write-Warn "darner.exe get-dlss exited with code $LASTEXITCODE." }
                } finally { Pop-Location }
            }
        } elseif ($script:HasNvidia) {
            Write-Ok "DLSS files already present in $dlssDir"
        }

        if (($script:HasAmd -or -not $script:HasNvidia) -and -not (Test-Path -LiteralPath $fsrDir)) {
            if ($PSCmdlet.ShouldProcess($runnerExe, 'Download AMD FSR files (darner.exe get-fsr)')) {
                Write-Info 'Fetching AMD FSR files via darner.exe get-fsr ...'
                Push-Location $builtDir
                try {
                    & $runnerExe get-fsr
                    if ($LASTEXITCODE -eq 0) { Write-Ok 'FSR files downloaded.' }
                    else { Write-Warn "darner.exe get-fsr exited with code $LASTEXITCODE." }
                } finally { Pop-Location }
            }
        } elseif (Test-Path -LiteralPath $fsrDir) {
            Write-Ok "FSR files already present in $fsrDir"
        }
    } else {
        Write-Info 'Skipping get-dlss/get-fsr because darner.exe is not built yet.'
    }

    # NVIDIA Shader Heap (2048 MiB prevents 0x887A0005 crashes)
    if ($SkipNvProfile) {
        Write-Info 'Skipping NVIDIA shader heap setup (-SkipNvProfile).'
    } elseif ($script:HasNvidia -and $runnerExe) {
        if ($PSCmdlet.ShouldProcess('NVIDIA driver profile', 'Check and set shader heap to 2048 MiB (darner.exe nv-profile --mb 2048)')) {
            $nvOut = (Invoke-NativeMerged { & $runnerExe nv-profile }) -join "`n"
            if ($nvOut -match '2048|3072|4096') {
                Write-Ok 'NVIDIA shader heap is already >= 2048 MiB.'
            } else {
                Write-Info 'Setting NVIDIA shader heap to 2048 MiB...'
                if (Test-IsAdmin) {
                    & $runnerExe nv-profile --mb 2048
                    if ($LASTEXITCODE -eq 0) { Write-Ok 'NVIDIA shader heap set to 2048 MiB.' }
                    else { Write-Warn "darner.exe nv-profile --mb 2048 exited with code $LASTEXITCODE." }
                } else {
                    Write-Info 'Requesting elevation (UAC) to run darner.exe nv-profile --mb 2048...'
                    try {
                        $p = Start-Process -FilePath $runnerExe -ArgumentList 'nv-profile', '--mb', '2048' -Verb RunAs -Wait -PassThru
                        if ($p.ExitCode -eq 0) { Write-Ok 'NVIDIA shader heap set to 2048 MiB.' }
                        else { Write-Warn "Elevated nv-profile exited with code $($p.ExitCode)." }
                    } catch {
                        Write-Warn "Skipped elevated nv-profile ($($_.Exception.Message))."
                    }
                }
            }
        }
    }
}

# ===========================================================================
# Module: Install `darner` CLI to User PATH + Desktop Shortcut
# ===========================================================================

function Install-DarnerPathShim {
    param([switch]$Quiet)
    if ($SkipPathInstall) {
        if (-not $Quiet) { Write-Info 'PATH shim installation skipped (-SkipPathInstall).' }
        return
    }
    $managedPs1 = Join-Path $ManagerDir 'setup-darner.ps1'
    $shimCmd = Join-Path $ManagerDir 'darner.cmd'

    if ($PSCmdlet.ShouldProcess($ManagerDir, 'Install darner command to User PATH and create Desktop shortcut')) {
        New-Item -ItemType Directory -Force -Path $ManagerDir | Out-Null
        if ($PSCommandPath -and ($PSCommandPath -ne $managedPs1)) {
            Copy-Item -LiteralPath $PSCommandPath -Destination $managedPs1 -Force
        }

        $cmdContent = @"
@echo off
setlocal
title Darner Manager
set "SCRIPT_DIR=%~dp0"
if "%~1"=="" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%setup-darner.ps1" -Action menu -PauseOnExit
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%setup-darner.ps1" %*
)
exit /b %ERRORLEVEL%
"@
        Set-Content -LiteralPath $shimCmd -Value $cmdContent -Encoding ASCII

        # Add %LOCALAPPDATA%\DarnerManager to User PATH if not already there.
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $existingParts = @()
        if (-not [string]::IsNullOrWhiteSpace($userPath)) {
            $existingParts = @($userPath -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        $alreadyInPath = $false
        foreach ($p in $existingParts) {
            if ($p.TrimEnd('\').Equals($ManagerDir.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
                $alreadyInPath = $true
                break
            }
        }
        if (-not $alreadyInPath) {
            $newUserPath = if ($existingParts.Count -gt 0) { ($existingParts -join ';') + ';' + $ManagerDir } else { $ManagerDir }
            [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
            Refresh-SessionPath
            if (-not $Quiet) {
                Write-Ok "Added $ManagerDir to User PATH. You can now run 'darner', 'darner play', 'darner update', or 'darner compile' from any terminal."
            }
        } else {
            if (-not $Quiet) {
                Write-Ok "User PATH already contains $ManagerDir ('darner' command ready)."
            }
        }

        # Create a Desktop shortcut for easy double-clicking.
        try {
            $desktopDir = [Environment]::GetFolderPath('Desktop')
            if ($desktopDir -and (Test-Path -LiteralPath $desktopDir)) {
                $lnkPath = Join-Path $desktopDir 'Darner.lnk'
                $wsh = New-Object -ComObject WScript.Shell
                $sc = $wsh.CreateShortcut($lnkPath)
                $sc.TargetPath = $shimCmd
                $sc.WorkingDirectory = $ManagerDir
                $sc.Description = 'Darner Manager (Play, Update, Compile, Install)'
                $icoPath = Join-Path $script:Config.InstallDir 'apps\darner\darner.ico'
                if (Test-Path -LiteralPath $icoPath) {
                    $sc.IconLocation = $icoPath
                }
                $sc.Save()
                if (-not $Quiet) {
                    Write-Ok "Created Desktop shortcut: $lnkPath"
                }
            }
        } catch {
            if (-not $Quiet) {
                Write-Info "Could not create Desktop shortcut (non-fatal): $($_.Exception.Message)"
            }
        }
    }
}

# ===========================================================================
# Modular Action Paths: Install / Compile / Update / Play
# ===========================================================================

function Invoke-CompilePath {
    param([switch]$Standalone)
    if ($Standalone) {
        Write-Banner 'Darner Compile'
        Reset-Steps -Total 2
        Write-Step "Build Darner from source (profile: $($script:Config.BuildProfile))"
    }

    $repoDir = $script:Config.InstallDir
    $profile = $script:Config.BuildProfile
    $builtExe = Get-BuiltExePath

    if ($SkipBuild) {
        Write-Info 'Build skipped (-SkipBuild).'
    } else {
        if (-not $WhatIfPreference -and -not (Test-Path -LiteralPath (Join-Path $repoDir 'Cargo.toml'))) {
            throw "Darner repository not found at $repoDir. Run 'darner install' first."
        }
        Refresh-SessionPath
        if (-not $WhatIfPreference -and -not (Test-CommandExists 'cargo')) {
            throw 'cargo not found on PATH. Run install first, or restart your terminal if Rust was just installed.'
        }
        if ($PSCmdlet.ShouldProcess($repoDir, "cargo build --locked --profile $profile -p darner")) {
            Push-Location $repoDir
            try {
                if ($RunTests) {
                    Write-Info 'Running cargo test --workspace ...'
                    & cargo test --workspace
                    if ($LASTEXITCODE -ne 0) { throw "cargo test --workspace failed with exit code $LASTEXITCODE." }
                    Write-Ok 'Workspace tests passed.'
                }

                $cargoArgs = @('build', '--locked', '--profile', $profile, '-p', 'darner')
                if ($profile -eq 'diag') {
                    $cargoArgs += @('--features', 'diagnostics')
                }
                Write-Info ("Running: cargo {0}" -f ($cargoArgs -join ' '))
                $sw = [Diagnostics.Stopwatch]::StartNew()
                & cargo @cargoArgs
                $buildCode = $LASTEXITCODE
                $sw.Stop()
                if ($buildCode -ne 0) {
                    throw "cargo build failed with exit code $buildCode."
                }
                if (-not (Test-Path -LiteralPath $builtExe)) {
                    throw "Build succeeded but $builtExe was not found."
                }
                $exeItem = Get-Item -LiteralPath $builtExe
                Write-Ok ("Built {0} ({1:N1} MB) in {2}s" -f $exeItem.FullName, ($exeItem.Length / 1MB), [int]$sw.Elapsed.TotalSeconds)
                $shaderReplaceDir = Join-Path $repoDir 'target\shader-replace'
                if (Test-Path -LiteralPath $shaderReplaceDir) {
                    $dxilCount = @(Get-ChildItem -LiteralPath $shaderReplaceDir -Recurse -Filter '*.dxil' -ErrorAction SilentlyContinue).Count
                    Write-Ok "Compiled replacement shaders ready ($dxilCount .dxil files)."
                }
            } finally {
                Pop-Location
            }
        }
    }

    if ($Standalone) {
        Write-Step 'Verify runtime files (Agility SDK, DLSS/FSR, NVIDIA shader heap)'
        # Ensure GPU flags are populated when invoked standalone.
        $nvGpu = Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX|Quadro' } | Select-Object -First 1
        if ($nvGpu) { $script:HasNvidia = $true }
        Invoke-ProvisionRuntime
        Save-ManagerConfig -Config $script:Config
    }
}

function Invoke-InstallPath {
    Write-Banner "Darner New-PC Full Setup (v$ScriptVersion)"
    Reset-Steps -Total 8

    Write-Step 'System and GPU preflight'
    Invoke-SystemPreflight

    Write-Step 'Download (if URLs provided), extract, and clean up game archives'
    Invoke-DownloadGameArchives
    Invoke-ExtractGameArchives

    Write-Step 'Check / update NVIDIA GeForce Game Ready Driver'
    Invoke-NvidiaDriverCheck

    Write-Step 'Install build prerequisites (VC++ Redist, Git, VS 2022 C++ Build Tools, Rust)'
    Invoke-InstallPrerequisites

    Write-Step 'Clone / sync latest tagged release of Darner'
    $null = Invoke-SyncRepository

    Write-Step "Compile Darner from source (profile: $($script:Config.BuildProfile))"
    Invoke-CompilePath

    Write-Step 'Provision runtime files (Agility SDK, DLSS/FSR, NVIDIA shader heap)'
    Invoke-ProvisionRuntime

    Write-Step 'Install darner command to PATH & save config'
    Install-DarnerPathShim
    Save-ManagerConfig -Config $script:Config

    $builtExe = Get-BuiltExePath
    $gameCheck = Test-GameFolder -Path $script:Config.GameDir

    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host '  Setup Complete                                            ' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ("  Repo folder : {0}" -f $script:Config.InstallDir)
    Write-Host ("  Binary path : {0}" -f $builtExe)
    if ($gameCheck.Valid) {
        Write-Host ("  Game folder : {0} (verified)" -f $script:Config.GameDir)
    }
    Write-Host '  CLI commands: darner | darner play | darner update | darner compile'
    Write-Host ''
    Write-Host 'First-run tips for a new PC:' -ForegroundColor Cyan
    Write-Host '  - Your VERY FIRST run (and the first run after any Darner or driver update) will be very slow'
    Write-Host '    while shaders compile. Wait until you are in the game world, then close cleanly with Alt+F4'
    Write-Host '    so the compiled shaders are saved. Future launches will be much faster!'
    if ($script:HasNvidia) {
        Write-Host '  - First launch auto-detects settings for your GPU/VRAM (on 8 GB cards like RTX 5060: Series S + DLSS).'
        Write-Host '  - Press F1 in-game for settings (RTX 40/50 cards have built-in MFG Unlocker under F1 > Frame generation).'
    }
    Write-Host '  - After the logos, a plain grey idle screen is normal: press Enter (or Start/A on controller).'
    Write-Host ''
}

function Invoke-UpdatePath {
    Write-Banner "Update Darner (v$ScriptVersion)"
    Reset-Steps -Total 4

    Write-Step 'Check / update NVIDIA GeForce Game Ready Driver'
    Invoke-NvidiaDriverCheck

    Write-Step 'Sync latest tagged release of Darner'
    $changed = Invoke-SyncRepository

    Write-Step "Rebuild Darner (profile: $($script:Config.BuildProfile))"
    $builtExe = Get-BuiltExePath
    if ($changed -or -not (Test-Path -LiteralPath $builtExe) -or $WhatIfPreference) {
        Invoke-CompilePath
    } else {
        Write-Ok "Already built for the latest release ($builtExe). Use 'darner compile' to force a rebuild."
    }

    Write-Step 'Verify runtime files & PATH shim'
    Invoke-ProvisionRuntime
    Install-DarnerPathShim
    Save-ManagerConfig -Config $script:Config

    Write-Ok 'Darner update complete.'
}

function Invoke-PlayPath {
    Write-Banner 'Launch Darner'

    $builtExe = Get-BuiltExePath
    if (-not (Test-Path -LiteralPath $builtExe)) {
        if ($WhatIfPreference) {
            Write-Info "WhatIf: would launch $builtExe"
            return
        }
        throw "Built darner.exe not found at $builtExe. Run 'darner install' or 'darner compile' first."
    }

    $gameDir = $script:Config.GameDir
    if ([string]::IsNullOrWhiteSpace($gameDir)) {
        $defaultGameDir = Join-Path $DownloadsDir 'GTA6.Xbox.v1.0.2.1-CYBERLEEK'
        if (Test-Path -LiteralPath $defaultGameDir) {
            $gameDir = $defaultGameDir
            $script:Config.GameDir = $gameDir
            Save-ManagerConfig -Config $script:Config
        }
    }

    $check = Test-GameFolder -Path $gameDir
    if (-not $check.Valid) {
        if (-not $NonInteractive) {
            $prompted = Read-Host 'Enter path to your unpacked game folder (containing game_scarlett_master.exe)'
            if (-not [string]::IsNullOrWhiteSpace($prompted)) {
                $gameDir = $prompted.Trim().Trim('"')
                $check = Test-GameFolder -Path $gameDir
                if ($check.Valid) {
                    $script:Config.GameDir = $gameDir
                    Save-ManagerConfig -Config $script:Config
                }
            }
        }
        if (-not $check.Valid) {
            throw "Game folder invalid: $($check.Reason). Run 'darner install' to extract your Downloads zips."
        }
    }

    $argsList = @('run', $check.Exe, '--execute')
    if (-not [string]::IsNullOrWhiteSpace($Console)) {
        $argsList += @('--console', $Console)
    }
    if ($ExtraArgs -and $ExtraArgs.Count -gt 0) {
        $argsList += $ExtraArgs
    }

    Write-Ok "Binary : $builtExe"
    Write-Ok "Game   : $($check.Exe)"
    Write-Info ("Args   : {0}" -f ($argsList -join ' '))

    if ($PSCmdlet.ShouldProcess($builtExe, "Launch Darner ($($argsList -join ' '))")) {
        & $builtExe @argsList
        Write-Info "Darner exited with code $LASTEXITCODE."
    }
}

function Invoke-PreloadPath {
    Write-Banner 'Preload Darner Shaders'

    $builtExe = Get-BuiltExePath
    if (-not (Test-Path -LiteralPath $builtExe)) {
        if ($WhatIfPreference) {
            Write-Info "WhatIf: would run $builtExe preload"
            return
        }
        throw "Built darner.exe not found at $builtExe. Run 'darner install' or 'darner compile' first."
    }

    $gameDir = $script:Config.GameDir
    if ([string]::IsNullOrWhiteSpace($gameDir)) {
        $defaultGameDir = Join-Path $DownloadsDir 'GTA6.Xbox.v1.0.2.1-CYBERLEEK'
        if (Test-Path -LiteralPath $defaultGameDir) {
            $gameDir = $defaultGameDir
            $script:Config.GameDir = $gameDir
            Save-ManagerConfig -Config $script:Config
        }
    }

    $check = Test-GameFolder -Path $gameDir
    if (-not $check.Valid) {
        throw "Game folder invalid: $($check.Reason). Run 'darner install' first."
    }

    $pipeDir = Join-Path $env:LOCALAPPDATA 'darner\cache-next\pipelines'
    $drawnFile = Join-Path $pipeDir 'drawn-pipelines.txt'
    $hasDrawn = Test-Path -LiteralPath $drawnFile

    $modeFlag = if ($hasDrawn) { '--used' } else { '--all' }
    if (-not $NonInteractive -and -not $WhatIfPreference) {
        if ($hasDrawn) {
            Write-Ok "Found drawn-pipelines.txt in $pipeDir"
            Write-Host '  [1] Fast preload (--used, ~2-5 min — recommended)' -ForegroundColor Green
            Write-Host '  [2] Full preload (--all, ~30-90 min — compiles every pipeline)' -ForegroundColor Yellow
            $pick = (Read-Host 'Choose preload mode [1-2, default 1]').Trim()
            if ($pick -eq '2') { $modeFlag = '--all' } else { $modeFlag = '--used' }
        } else {
            Write-Warn "No drawn-pipelines.txt found in $pipeDir yet."
            Write-Info 'Running --all compiles every shader (~30-90 min). You can also drop a drawn-pipelines.txt into that folder for a ~2 min --used preload.'
            $confirm = (Read-Host 'Continue with full --all preload? [y/N]').Trim()
            if ($confirm -notmatch '^[yY]') {
                Write-Info 'Preload cancelled.'
                return
            }
            $modeFlag = '--all'
        }
    }

    $argsList = @('preload', $modeFlag)
    # Cap parallel preload workers on <= 20 GB RAM systems so shader compilation doesn't thrash the pagefile.
    $hasCustomJobs = $false
    if ($ExtraArgs) {
        foreach ($ea in $ExtraArgs) {
            if ($ea -match '^--jobs(=|$)|^-j') { $hasCustomJobs = $true; break }
        }
    }
    if (-not $hasCustomJobs) {
        try {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
            if ($cs -and $cs.TotalPhysicalMemory) {
                $ramGb = [math]::Round($cs.TotalPhysicalMemory / 1GB)
                if ($ramGb -le 20) {
                    Write-Info "Detected $ramGb GB RAM - capping preload workers to --jobs 4 to avoid pagefile thrashing."
                    $argsList += @('--jobs', '4')
                }
            }
        } catch { }
    }
    $argsList += $check.Exe
    if ($ExtraArgs -and $ExtraArgs.Count -gt 0) {
        $argsList += $ExtraArgs
    }

    Write-Info ("Running: {0} {1}" -f $builtExe, ($argsList -join ' '))
    if ($PSCmdlet.ShouldProcess($builtExe, "Preload shaders ($($argsList -join ' '))")) {
        & $builtExe @argsList
        if ($LASTEXITCODE -eq 0) {
            Write-Ok 'Shader preload complete.'
        } else {
            Write-Warn "darner.exe preload exited with code $LASTEXITCODE."
        }
    }
}

# ===========================================================================
# XSEmu Launcher: Install, Desktop Shortcut, Save Migration, and Launch
# ===========================================================================

function Find-XSEmuExe {
    $base = $script:Config.XSEmuDir
    if ([string]::IsNullOrWhiteSpace($base) -or -not (Test-Path -LiteralPath $base)) {
        return $null
    }
    $candidates = @(
        (Join-Path $base 'bin\XSEmuLauncher.exe'),
        (Join-Path $base 'XSEmuLauncher\bin\XSEmuLauncher.exe'),
        (Join-Path $base 'XSEmuLauncher.exe')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $found = Get-ChildItem -LiteralPath $base -Filter 'XSEmuLauncher.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function New-XSEmuDesktopShortcut {
    param(
        [Parameter(Mandatory = $true)][string]$ExePath,
        [switch]$Quiet
    )
    if ($SkipPathInstall) {
        if (-not $Quiet) { Write-Info 'Desktop shortcut skipped (-SkipPathInstall).' }
        return
    }
    if (-not $PSCmdlet.ShouldProcess($ExePath, 'Create XSEmu Launcher Desktop shortcut')) {
        return
    }
    try {
        $desktopDir = [Environment]::GetFolderPath('Desktop')
        if ($desktopDir -and (Test-Path -LiteralPath $desktopDir)) {
            $lnkPath = Join-Path $desktopDir 'XSEmu Launcher.lnk'
            $wsh = New-Object -ComObject WScript.Shell
            $sc = $wsh.CreateShortcut($lnkPath)
            $sc.TargetPath = $ExePath
            $sc.WorkingDirectory = (Split-Path -Parent $ExePath)
            $sc.Description = 'XSEmu Launcher (Manage runners such as VODKA & Darner)'
            $sc.IconLocation = "$ExePath,0"
            $sc.Save()
            if (-not $Quiet) {
                Write-Ok "Created Desktop shortcut: $lnkPath"
            }
        }
    } catch {
        if (-not $Quiet) {
            Write-Warn "Could not create XSEmu Desktop shortcut (non-fatal): $($_.Exception.Message)"
        }
    }
}

function Find-DarnerSavesDir {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'darner\data\7952987A\saves'),
        (Join-Path $env:LOCALAPPDATA 'darner\data-nvidia\7952987A\saves')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) {
            $files = @(Get-ChildItem -LiteralPath $c -Recurse -File -ErrorAction SilentlyContinue)
            if ($files.Count -gt 0) { return $c }
        }
    }
    return $candidates[0]
}

function Get-SaveContainerIndex {
    param([string]$RootDir)
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($RootDir) -or -not (Test-Path -LiteralPath $RootDir)) {
        return $map
    }
    $rootNorm = $RootDir.TrimEnd('\') + '\'
    # Each save container lives at <XUID>\<SCID>\<ContainerName~Hash>\v<N>\(manifest, 0, 1, ...)
    $manifests = @(Get-ChildItem -LiteralPath $RootDir -Filter 'manifest' -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($mf in $manifests) {
        $genDir = $mf.Directory
        if (-not $genDir -or $genDir.Name -notmatch '^v(\d+)$') { continue }
        $genNum = [int]$Matches[1]
        $containerDir = $genDir.Parent
        if (-not $containerDir) { continue }
        if (-not $containerDir.FullName.StartsWith($rootNorm, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

        $relContainer = $containerDir.FullName.Substring($rootNorm.Length)
        $key = $relContainer.ToLowerInvariant()
        if ($map.ContainsKey($key) -and $map[$key].GenNum -ge $genNum) { continue }

        $genFiles = @(Get-ChildItem -LiteralPath $genDir.FullName -File -ErrorAction SilentlyContinue | Sort-Object Name)
        $newestUtc = $mf.LastWriteTimeUtc
        $hashParts = New-Object System.Collections.Generic.List[string]
        foreach ($gf in $genFiles) {
            if ($gf.LastWriteTimeUtc -gt $newestUtc) { $newestUtc = $gf.LastWriteTimeUtc }
            $h = ''
            try {
                $h = (Get-FileHash -LiteralPath $gf.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
            } catch {
                $h = "len:$($gf.Length)|ticks:$($gf.LastWriteTimeUtc.Ticks)"
            }
            $hashParts.Add("$($gf.Name.ToLowerInvariant())=$h")
        }

        $displaySlot = ($containerDir.Name -split '~')[0]
        $map[$key] = @{
            RelContainer     = $relContainer
            SlotName         = $displaySlot
            ContainerPath    = $containerDir.FullName
            GenDirName       = $genDir.Name
            GenNum           = $genNum
            FileCount        = $genFiles.Count
            LastWriteTimeUtc = $newestUtc
            ContentSig       = ($hashParts -join ';')
        }
    }
    return $map
}

function Get-InstalledXSEmuRunnerDirs {
    $runnersRoot = Join-Path $env:LOCALAPPDATA 'XSEmu\runners'
    if (-not (Test-Path -LiteralPath $runnersRoot)) {
        return @()
    }
    return @(Get-ChildItem -LiteralPath $runnersRoot -Directory -ErrorAction SilentlyContinue | Where-Object {
        ($_.Name -notlike '_*') -and (
            (Test-Path -LiteralPath (Join-Path $_.FullName 'runner.json')) -or
            (Test-Path -LiteralPath (Join-Path $_.FullName 'adopted.json')) -or
            (Test-Path -LiteralPath (Join-Path $_.FullName 'data'))
        )
    })
}

function Invoke-MigrateDarnerSavesToXSEmu {
    param([switch]$Standalone)
    if ($Standalone) {
        Write-Banner 'Two-Way Save Sync: Darner <-> XSEmu Runners'
    }

    $darnerSaves = Find-DarnerSavesDir
    $darnerIndex = Get-SaveContainerIndex -RootDir $darnerSaves
    $runnerDirs = @(Get-InstalledXSEmuRunnerDirs)

    # Build unified list of external save targets: all installed XSEmu runners + standalone VODKA (if present).
    $syncTargets = New-Object System.Collections.Generic.List[object]
    foreach ($rDir in $runnerDirs) {
        $syncTargets.Add([PSCustomObject]@{
            Name      = $rDir.Name
            Label     = "XSEmu '$($rDir.Name)'"
            SavesPath = (Join-Path $rDir.FullName 'data\7952987A\saves')
        })
    }
    $standaloneVodkaRoot = Join-Path $env:APPDATA 'app.skuza.vodka'
    if (Test-Path -LiteralPath $standaloneVodkaRoot) {
        $syncTargets.Add([PSCustomObject]@{
            Name      = 'vodka-standalone'
            Label     = 'VODKA (standalone)'
            SavesPath = (Join-Path $standaloneVodkaRoot 'data\7952987A\saves')
        })
    }

    if ($darnerIndex.Count -gt 0) {
        Write-Ok ("Darner saves ({0} slot(s)): {1}" -f $darnerIndex.Count, $darnerSaves)
    } else {
        Write-Info "No Darner save slots found yet at: $darnerSaves"
    }

    # In non-standalone mode (called during [8] Install XSEmu), always take a safety backup of Darner saves first.
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    if (-not $Standalone -and $darnerIndex.Count -gt 0) {
        $backupRoot = Join-Path $env:LOCALAPPDATA "darner\backups\saves-before-xsemu-$stamp"
        if ($PSCmdlet.ShouldProcess($backupRoot, "Back up Darner saves from $darnerSaves")) {
            New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
            Copy-Item -Path (Join-Path $darnerSaves '*') -Destination $backupRoot -Recurse -Force
            Write-Ok ("Backed up {0} Darner save slot(s) to: {1}" -f $darnerIndex.Count, $backupRoot)
        }
    }

    if ($syncTargets.Count -eq 0) {
        Write-Info 'No XSEmu runners or standalone VODKA installs found yet.'
        Write-Info 'Once you install VODKA (or another runner) in XSEmu Launcher, XSEmu auto-detects %LOCALAPPDATA%\darner\data on Play, or you can re-run [M] for two-way sync.'
        return
    }

    # Resolve junction targets so we never try to sync a folder onto itself when leaf 'saves' junctions are active.
    $resolveRealPath = {
        param([string]$p)
        if (-not (Test-Path -LiteralPath $p)) { return $p.TrimEnd('\').ToLowerInvariant() }
        $it = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
        if ($it -and $it.LinkType -and $it.Target) {
            $t = @($it.Target)[0]
            if ($t) { return $t.TrimEnd('\').ToLowerInvariant() }
        }
        return $it.FullName.TrimEnd('\').ToLowerInvariant()
    }
    $darnerReal = & $resolveRealPath $darnerSaves

    # Build a complete, container-level two-way sync plan across Darner <-> every installed XSEmu runner & standalone VODKA.
    $plannedOps = New-Object System.Collections.Generic.List[object]
    $summaryLines = New-Object System.Collections.Generic.List[string]
    $darnerIncoming = @{}

    foreach ($target in $syncTargets) {
        $runnerSaves = $target.SavesPath
        if ((& $resolveRealPath $runnerSaves) -eq $darnerReal) {
            Write-Ok ("  {0} already shares the same saves folder via junction." -f $target.Label)
            continue
        }
        $runnerIndex = Get-SaveContainerIndex -RootDir $runnerSaves
        $allKeys = @{}
        foreach ($k in $darnerIndex.Keys) { $allKeys[$k] = $true }
        foreach ($k in $runnerIndex.Keys) { $allKeys[$k] = $true }

        $toRunnerNew = 0
        $toRunnerOverwrite = 0
        $toDarnerNew = 0
        $toDarnerOverwrite = 0
        $newestToRunner = $null
        $newestToDarner = $null
        $toRunnerSlots = New-Object System.Collections.Generic.List[string]
        $toDarnerSlots = New-Object System.Collections.Generic.List[string]

        foreach ($k in $allKeys.Keys) {
            $inD = $darnerIndex.ContainsKey($k)
            $inR = $runnerIndex.ContainsKey($k)

            if ($inD -and -not $inR) {
                $dc = $darnerIndex[$k]
                $plannedOps.Add(@{
                    Direction       = "Darner -> $($target.Name)"
                    RunnerName      = $target.Name
                    SourceSide      = 'darner'
                    DestSide        = $target.Name
                    SourceContainer = $dc.ContainerPath
                    DestContainer   = (Join-Path $runnerSaves $dc.RelContainer)
                    DestRoot        = $runnerSaves
                    SlotName        = $dc.SlotName
                    Reason          = 'new'
                    IsOverwrite     = $false
                    SrcTimeUtc      = $dc.LastWriteTimeUtc
                })
                $toRunnerNew++
                $toRunnerSlots.Add($dc.SlotName)
                if ($null -eq $newestToRunner -or $dc.LastWriteTimeUtc -gt $newestToRunner) { $newestToRunner = $dc.LastWriteTimeUtc }
            } elseif ($inR -and -not $inD) {
                if (-not $Standalone) { continue }
                $rc = $runnerIndex[$k]
                $take = $true
                if ($darnerIncoming.ContainsKey($k) -and $darnerIncoming[$k].SrcTimeUtc -ge $rc.LastWriteTimeUtc) {
                    $take = $false
                }
                if ($take) {
                    $darnerIncoming[$k] = @{
                        Direction       = "$($target.Name) -> Darner"
                        RunnerName      = $target.Name
                        SourceSide      = $target.Name
                        DestSide        = 'darner'
                        SourceContainer = $rc.ContainerPath
                        DestContainer   = (Join-Path $darnerSaves $rc.RelContainer)
                        DestRoot        = $darnerSaves
                        SlotName        = $rc.SlotName
                        Reason          = 'new'
                        IsOverwrite     = $false
                        SrcTimeUtc      = $rc.LastWriteTimeUtc
                    }
                    $toDarnerNew++
                    $toDarnerSlots.Add($rc.SlotName)
                    if ($null -eq $newestToDarner -or $rc.LastWriteTimeUtc -gt $newestToDarner) { $newestToDarner = $rc.LastWriteTimeUtc }
                }
            } else {
                $dc = $darnerIndex[$k]
                $rc = $runnerIndex[$k]
                if ($dc.ContentSig -eq $rc.ContentSig) { continue }
                if (-not $Standalone) { continue }

                if ($dc.LastWriteTimeUtc -ge $rc.LastWriteTimeUtc) {
                    $plannedOps.Add(@{
                        Direction       = "Darner -> $($target.Name)"
                        RunnerName      = $target.Name
                        SourceSide      = 'darner'
                        DestSide        = $target.Name
                        SourceContainer = $dc.ContainerPath
                        DestContainer   = (Join-Path $runnerSaves $dc.RelContainer)
                        DestRoot        = $runnerSaves
                        SlotName        = $dc.SlotName
                        Reason          = if ($dc.LastWriteTimeUtc -gt $rc.LastWriteTimeUtc) { 'newer' } else { 'differs' }
                        IsOverwrite     = $true
                        SrcTimeUtc      = $dc.LastWriteTimeUtc
                    })
                    $toRunnerOverwrite++
                    $toRunnerSlots.Add($dc.SlotName)
                    if ($null -eq $newestToRunner -or $dc.LastWriteTimeUtc -gt $newestToRunner) { $newestToRunner = $dc.LastWriteTimeUtc }
                } else {
                    $take = $true
                    if ($darnerIncoming.ContainsKey($k) -and $darnerIncoming[$k].SrcTimeUtc -ge $rc.LastWriteTimeUtc) {
                        $take = $false
                    }
                    if ($take) {
                        $darnerIncoming[$k] = @{
                            Direction       = "$($target.Name) -> Darner"
                            RunnerName      = $target.Name
                            SourceSide      = $target.Name
                            DestSide        = 'darner'
                            SourceContainer = $rc.ContainerPath
                            DestContainer   = (Join-Path $darnerSaves $rc.RelContainer)
                            DestRoot        = $darnerSaves
                            SlotName        = $rc.SlotName
                            Reason          = 'newer'
                            IsOverwrite     = $true
                            SrcTimeUtc      = $rc.LastWriteTimeUtc
                        }
                        $toDarnerOverwrite++
                        $toDarnerSlots.Add($rc.SlotName)
                        if ($null -eq $newestToDarner -or $rc.LastWriteTimeUtc -gt $newestToDarner) { $newestToDarner = $rc.LastWriteTimeUtc }
                    }
                }
            }
        }

        if (($toRunnerNew + $toRunnerOverwrite) -gt 0) {
            $ts = $newestToRunner.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
            $slotPreview = ($toRunnerSlots | Sort-Object -Unique) -join ', '
            $summaryLines.Add(("  Darner -> {0}: {1} new, {2} overwrite(s) [{3}] (newest: {4})" -f $target.Label, $toRunnerNew, $toRunnerOverwrite, $slotPreview, $ts))
        }
        if (($toDarnerNew + $toDarnerOverwrite) -gt 0) {
            $ts = $newestToDarner.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
            $slotPreview = ($toDarnerSlots | Sort-Object -Unique) -join ', '
            $summaryLines.Add(("  {0} -> Darner: {1} new, {2} overwrite(s) [{3}] (newest: {4})" -f $target.Label, $toDarnerNew, $toDarnerOverwrite, $slotPreview, $ts))
        }
    }

    foreach ($k in $darnerIncoming.Keys) {
        $plannedOps.Add($darnerIncoming[$k])
    }

    if ($plannedOps.Count -eq 0) {
        Write-Ok 'All save slots between Darner and installed XSEmu runners are already in sync (0 differences).'
        Write-Info 'XSEmu Launcher also auto-detects %LOCALAPPDATA%\darner\data and syncs saves on Play.'
        return
    }

    Write-Host ''
    Write-Host 'Planned two-way save sync (whole save slots, real folders only, never settings.ini or junctions):' -ForegroundColor Cyan
    foreach ($line in $summaryLines) {
        Write-Host $line -ForegroundColor White
    }
    Write-Host ("  Total save slots to sync: {0} ({1} overwrite(s))" -f $plannedOps.Count, (@($plannedOps | Where-Object { $_.IsOverwrite }).Count)) -ForegroundColor Yellow
    Write-Host ''

    if ($Standalone -and -not $NonInteractive -and -not $WhatIfPreference) {
        $ans = (Read-Host 'Apply all save sync changes above? (Automatic backups will be created first) [y/N]').Trim()
        if ($ans -notmatch '^[yY]') {
            Write-Info 'Save sync cancelled. No files were changed.'
            return
        }
    }

    # Back up every destination folder that currently has files before writing anything.
    $backedUp = @{}
    foreach ($op in $plannedOps) {
        $destRoot = $op.DestRoot
        if (-not $backedUp.ContainsKey($destRoot)) {
            $backedUp[$destRoot] = $true
            if (Test-Path -LiteralPath $destRoot) {
                $existing = @(Get-ChildItem -LiteralPath $destRoot -Recurse -File -ErrorAction SilentlyContinue)
                if ($existing.Count -gt 0) {
                    $bakDir = Join-Path $env:LOCALAPPDATA ("darner\backups\sync-{0}\{1}" -f $stamp, $op.DestSide)
                    if ($PSCmdlet.ShouldProcess($bakDir, "Back up $($existing.Count) existing '$($op.DestSide)' save files")) {
                        New-Item -ItemType Directory -Force -Path $bakDir | Out-Null
                        Copy-Item -Path (Join-Path $destRoot '*') -Destination $bakDir -Recurse -Force
                        Write-Ok ("Backed up '{0}' ({1} files) -> {2}" -f $op.DestSide, $existing.Count, $bakDir)
                    }
                }
            }
        }
    }

    # Execute all planned container replacements cleanly in one batch.
    $syncedCount = 0
    foreach ($op in $plannedOps) {
        if ($PSCmdlet.ShouldProcess($op.DestContainer, "Sync slot '$($op.SlotName)' [$($op.Direction)] ($($op.Reason))")) {
            if (Test-Path -LiteralPath $op.DestContainer) {
                Remove-Item -LiteralPath $op.DestContainer -Recurse -Force
            }
            New-Item -ItemType Directory -Force -Path $op.DestContainer | Out-Null
            Copy-Item -Path (Join-Path $op.SourceContainer '*') -Destination $op.DestContainer -Recurse -Force
            $syncedCount++
        }
    }

    if (-not $WhatIfPreference) {
        Write-Ok ("Two-way save sync complete: synced {0} save slot(s)." -f $syncedCount)
    }
    Write-Info 'XSEmu Launcher also auto-detects %LOCALAPPDATA%\darner\data and syncs your newest saves on Play (Settings -> Saves -> Bring saves over at Play).'
}

function Invoke-InstallXSEmuPath {
    Write-Banner 'Install / Update XSEmu Launcher'
    Reset-Steps -Total 4

    # Do not overwrite while XSEmuLauncher is running.
    $running = @(Get-Process -Name 'XSEmuLauncher' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        throw 'XSEmuLauncher.exe is currently running. Please close XSEmu Launcher first and try again.'
    }

    Write-Step 'Checking latest official XSEmu Launcher release on GitHub'
    $headers = @{ 'User-Agent' = "darner-setup/$ScriptVersion" }
    $release = Invoke-RestMethod -Uri $XSEmuReleaseApi -Headers $headers -UseBasicParsing
    $tag = [string]$release.tag_name
    $asset = $release.assets | Where-Object { $_.name -eq 'XSEmuLauncher-windows.zip' } | Select-Object -First 1
    if (-not $asset) {
        throw "Could not find XSEmuLauncher-windows.zip in latest release ($tag) from $XSEmuReleaseApi."
    }
    $assetUrl = [string]$asset.browser_download_url
    $sizeMb = [math]::Round(([double]$asset.size) / 1MB, 1)
    Write-Ok "Latest release: XSEmu Launcher $tag ($sizeMb MB prebuilt Windows package)"

    Write-Step "Downloading XSEmu Launcher $tag"
    $destDir = $script:Config.XSEmuDir
    $zipPath = Join-Path $script:TempDir 'XSEmuLauncher-windows.zip'
    if ($PSCmdlet.ShouldProcess($destDir, "Download and install XSEmu Launcher $tag from $assetUrl")) {
        New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
        Invoke-DownloadFile -Url $assetUrl -Destination $zipPath -Resumable

        Write-Step "Extracting XSEmu Launcher to $destDir"
        $stageDir = Join-Path $script:TempDir 'xsemu-stage'
        if (Test-Path -LiteralPath $stageDir) {
            Remove-Item -LiteralPath $stageDir -Recurse -Force
        }
        New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
        Expand-ZipFast -ZipPath $zipPath -Destination $stageDir

        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
        Copy-ExtractedTree -SourceDir $stageDir -DestinationDir $destDir

        $xsemuExe = Find-XSEmuExe
        if (-not $xsemuExe) {
            throw "XSEmuLauncher.exe was not found under $destDir after extraction."
        }
        Write-Ok "Installed XSEmu Launcher: $xsemuExe"

        Write-Step 'Creating Desktop shortcut and backing up Darner saves'
        New-XSEmuDesktopShortcut -ExePath $xsemuExe
        Invoke-MigrateDarnerSavesToXSEmu
    } else {
        Write-Step "Extracting XSEmu Launcher to $destDir (WhatIf)"
        Write-Step 'Creating Desktop shortcut and backing up Darner saves (WhatIf)'
        Invoke-MigrateDarnerSavesToXSEmu
    }

    Write-Host ''
    Write-Ok "XSEmu Launcher $tag is ready!"
    Write-Host '  Next steps inside XSEmu Launcher:' -ForegroundColor Cyan
    if (-not [string]::IsNullOrWhiteSpace($script:Config.GameDir)) {
        Write-Host ("    1. Add your game folder: {0}" -f $script:Config.GameDir) -ForegroundColor White
    } else {
        Write-Host '    1. Add your unpacked game folder (containing game_scarlett_master.exe).' -ForegroundColor White
    }
    Write-Host '    2. Open Runners -> install VODKA (recommended for single-player FPS on RTX 5060 8 GB).' -ForegroundColor White
    Write-Host '    3. Hit Play — XSEmu automatically brings your Darner saves over (and backs them up first).' -ForegroundColor White
    Write-Host '    4. You can also run [M] in this menu any time to back up or copy saves manually.' -ForegroundColor White
}

function Invoke-LaunchXSEmuPath {
    Write-Banner 'Launch XSEmu Launcher'

    $xsemuExe = Find-XSEmuExe
    if (-not $xsemuExe) {
        if ($WhatIfPreference) {
            Write-Info "WhatIf: XSEmu Launcher not installed yet at $($script:Config.XSEmuDir); would install or launch it."
            return
        }
        if (-not $NonInteractive) {
            Write-Warn "XSEmu Launcher is not installed yet ($($script:Config.XSEmuDir))."
            $ans = (Read-Host 'Install XSEmu Launcher now? [Y/n]').Trim()
            if ($ans -eq '' -or $ans -match '^[yY]') {
                Invoke-InstallXSEmuPath
                $xsemuExe = Find-XSEmuExe
            }
        }
        if (-not $xsemuExe) {
            throw "XSEmu Launcher not found at $($script:Config.XSEmuDir). Run option [8] or 'darner xsemu-install' first."
        }
    }

    # Ensure Desktop shortcut exists when launching.
    $desktopLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'XSEmu Launcher.lnk'
    if (-not (Test-Path -LiteralPath $desktopLnk) -and -not $WhatIfPreference) {
        New-XSEmuDesktopShortcut -ExePath $xsemuExe -Quiet
    }

    Write-Ok "Launching: $xsemuExe"
    if ($PSCmdlet.ShouldProcess($xsemuExe, 'Launch XSEmu Launcher')) {
        Start-Process -FilePath $xsemuExe -WorkingDirectory (Split-Path -Parent $xsemuExe)
        Write-Ok 'XSEmu Launcher started.'
    }
}

function Find-XSEmuVodkaInstallDirs {
    $found = New-Object System.Collections.Generic.List[string]
    $runnersRoot = Join-Path $env:LOCALAPPDATA 'XSEmu\runners'
    if (Test-Path -LiteralPath $runnersRoot) {
        $vodkaRoots = @(Get-ChildItem -LiteralPath $runnersRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^vodka' })
        foreach ($vr in $vodkaRoots) {
            $exes = @(Get-ChildItem -LiteralPath $vr.FullName -Filter 'vodka.exe' -File -Recurse -ErrorAction SilentlyContinue)
            foreach ($exe in $exes) {
                $dir = Split-Path -Parent $exe.FullName
                if (-not $found.Contains($dir)) {
                    $found.Add($dir)
                }
            }
        }
    }
    return $found.ToArray()
}

function Find-MenyooDataFiles {
    param([string[]]$ExistingVodkaDirs = @())

    $rvasPath = $null
    $namesPath = $null
    $stageDir = Join-Path $script:TempDir 'menyoo-data-extract'

    # 1. Check Downloads and Desktop first (newest zip or loose JSONs take priority so updates work cleanly).
    $searchDirs = @(
        $DownloadsDir,
        ([Environment]::GetFolderPath('Desktop'))
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) }

    foreach ($dir in $searchDirs) {
        if (-not $rvasPath) {
            $cand = Join-Path $dir 'rvas.json'
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $rvasPath = $cand }
        }
        if (-not $namesPath) {
            $cand = Join-Path $dir 'names.json'
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $namesPath = $cand }
        }
    }

    # 2. Check for a menyoo-data*.zip / menyoo-offsets*.zip / rvas*.zip in Downloads or Desktop.
    if (-not $rvasPath -or -not $namesPath) {
        $zips = @()
        foreach ($dir in $searchDirs) {
            $zips += @(Get-ChildItem -LiteralPath $dir -Filter '*.zip' -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '(?i)^(menyoo[-_]?(data|offsets|rvas|json)|rvas)' })
        }
        $zips = @($zips | Sort-Object LastWriteTimeUtc -Descending)
        foreach ($z in $zips) {
            if ($rvasPath -and $namesPath) { break }
            if ($WhatIfPreference) {
                Write-Info ("WhatIf: would inspect '{0}' for rvas.json / names.json" -f $z.FullName)
                if (-not $rvasPath) { $rvasPath = "$($z.FullName)\rvas.json" }
                if (-not $namesPath) { $namesPath = "$($z.FullName)\names.json" }
                break
            }
            try {
                if (Test-Path -LiteralPath $stageDir) {
                    Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
                }
                New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
                Expand-ZipFast -ZipPath $z.FullName -Destination $stageDir
                if (-not $rvasPath) {
                    $rFile = Get-ChildItem -LiteralPath $stageDir -Filter 'rvas.json' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($rFile) { $rvasPath = $rFile.FullName }
                }
                if (-not $namesPath) {
                    $nFile = Get-ChildItem -LiteralPath $stageDir -Filter 'names.json' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($nFile) { $namesPath = $nFile.FullName }
                }
            } catch {
                Write-Warn ("Could not inspect archive '{0}': {1}" -f $z.Name, $_.Exception.Message)
            }
        }
    }

    # 3. Fall back to existing menyooStuff\rvas.json / names.json in any installed VODKA folder.
    foreach ($vDir in $ExistingVodkaDirs) {
        if (-not $rvasPath) {
            $cand = Join-Path $vDir 'menyooStuff\rvas.json'
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $rvasPath = $cand }
        }
        if (-not $namesPath) {
            $cand = Join-Path $vDir 'menyooStuff\names.json'
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $namesPath = $cand }
        }
    }

    return [PSCustomObject]@{
        RvasPath  = $rvasPath
        NamesPath = $namesPath
    }
}

function Invoke-InstallMenyooPath {
    Write-Banner 'Build & Install Menyoo DX12 (Trainer + Co-Op) for VODKA'
    Reset-Steps -Total 5

    # Ensure vodka.exe is not running before writing mods\MenyooDX12.dll.
    $runningVodka = @(Get-Process -Name 'vodka' -ErrorAction SilentlyContinue)
    if ($runningVodka.Count -gt 0) {
        throw 'vodka.exe is currently running. Close GTA VI first (Alt+F4) and try again.'
    }

    Write-Step 'Locating XSEmu VODKA install & offset files (rvas.json / names.json)'
    $vodkaDirs = @(Find-XSEmuVodkaInstallDirs | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($vodkaDirs.Count -eq 0) {
        if ($WhatIfPreference) {
            Write-Warn 'WhatIf: No XSEmu VODKA runner found under %LOCALAPPDATA%\XSEmu\runners\vodka*.'
            return
        }
        throw 'No XSEmu VODKA installation found under %LOCALAPPDATA%\XSEmu\runners. Open XSEmu Launcher -> Runners -> install VODKA first, then run [T] again.'
    }
    foreach ($vd in $vodkaDirs) {
        Write-Ok "Found XSEmu VODKA: $vd"
    }

    $dataFiles = Find-MenyooDataFiles -ExistingVodkaDirs $vodkaDirs
    if (-not $dataFiles.RvasPath) {
        if ($WhatIfPreference) {
            Write-Warn 'WhatIf: rvas.json not found in Downloads, Desktop, or existing menyooStuff.'
            return
        }
        Write-Host ''
        Write-Warn 'Could not find rvas.json (GTA VI memory offsets) in Downloads or Desktop.'
        Write-Host '  How to fix (takes 10 seconds):' -ForegroundColor Cyan
        Write-Host '    1. Download menyoo-data.zip (or rvas.json + names.json) from Discord into your Downloads folder.' -ForegroundColor White
        Write-Host '    2. Press [T] in this menu again — no need to unzip it!' -ForegroundColor White
        Write-Host ''
        throw 'rvas.json is required before building Menyoo DX12 from source.'
    }
    Write-Ok "Using rvas.json  : $($dataFiles.RvasPath)"
    if ($dataFiles.NamesPath) {
        Write-Ok "Using names.json : $($dataFiles.NamesPath)"
    } else {
        Write-Warn 'names.json not found (menu will still work, but vehicle/weapon catalog names may be limited).'
    }

    Write-Step 'Checking Git and Rust build toolchain'
    Refresh-SessionPath
    if (-not (Test-CommandExists 'git')) {
        throw 'Git is not installed. Run option [2] Install first.'
    }
    if (-not (Test-CommandExists 'cargo')) {
        throw 'Rust (cargo) is not installed. Run option [2] Install first.'
    }
    $rustcVerLine = (& rustc --version 2>$null | Select-Object -First 1)
    Write-Ok "Toolchain: $rustcVerLine"
    if ($rustcVerLine -match 'rustc\s+(\d+)\.(\d+)') {
        $rMaj = [int]$Matches[1]
        $rMin = [int]$Matches[2]
        if (($rMaj -lt 1) -or ($rMaj -eq 1 -and $rMin -lt 88)) {
            Write-Info 'Menyoo DX12 requires Rust 1.88+; updating Rust stable toolchain...'
            if ($PSCmdlet.ShouldProcess('rustup', 'Update Rust stable toolchain to >= 1.88')) {
                & rustup update stable
                if ($LASTEXITCODE -ne 0) { throw "rustup update stable failed with exit code $LASTEXITCODE." }
            }
        }
    }

    Write-Step 'Cloning / updating Menyoo DX12 source from GitHub'
    $menyooSrcDir = Join-Path $env:LOCALAPPDATA 'darner\menyoo-dx12'
    $menyooTag = 'main'
    if ($PSCmdlet.ShouldProcess($menyooSrcDir, "Sync $MenyooRepoUrl")) {
        if (-not (Test-Path -LiteralPath (Join-Path $menyooSrcDir '.git'))) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $menyooSrcDir) | Out-Null
            & git clone $MenyooRepoUrl $menyooSrcDir
            if ($LASTEXITCODE -ne 0) { throw "git clone $MenyooRepoUrl failed with exit code $LASTEXITCODE." }
        }
        Push-Location $menyooSrcDir
        try {
            & git fetch --tags --force origin
            if ($LASTEXITCODE -ne 0) { throw "git fetch failed with exit code $LASTEXITCODE." }
            $latestTag = (& git tag --sort=-v:refname 2>$null | Where-Object { $_ -match '^v\d+\.\d+' } | Select-Object -First 1)
            if (-not [string]::IsNullOrWhiteSpace([string]$latestTag)) {
                $menyooTag = ([string]$latestTag).Trim()
                Write-Ok "Checking out latest Menyoo DX12 release tag: $menyooTag"
                & git checkout --force $menyooTag
                if ($LASTEXITCODE -ne 0) { throw "git checkout $menyooTag failed with exit code $LASTEXITCODE." }
            } else {
                Write-Info 'No release tags found; using origin/main.'
                & git checkout --force origin/main
                if ($LASTEXITCODE -ne 0) { throw "git checkout origin/main failed with exit code $LASTEXITCODE." }
            }
        } finally {
            Pop-Location
        }
    }

    Write-Step 'Compiling Menyoo DX12 locally (Trainer + Co-Op, mods\MenyooDX12.dll)'
    $builtDll = Join-Path $menyooSrcDir 'target\release\dxgi.dll'
    if ($PSCmdlet.ShouldProcess($builtDll, 'Compile menyoo-dx12-proxy (coop,proxy-asi) from source')) {
        $prevRvas = $env:MENYOO_EMBED_RVAS_PATH
        $prevNames = $env:MENYOO_EMBED_NAMES_PATH
        Push-Location $menyooSrcDir
        try {
            $env:MENYOO_EMBED_RVAS_PATH = $dataFiles.RvasPath
            if ($dataFiles.NamesPath) {
                $env:MENYOO_EMBED_NAMES_PATH = $dataFiles.NamesPath
            }
            Write-Info 'Running cargo rustc --release -p menyoo-dx12-proxy --no-default-features --features coop,proxy-asi ...'
            $sw = [Diagnostics.Stopwatch]::StartNew()
            & cargo rustc --release -p menyoo-dx12-proxy --no-default-features --features coop,proxy-asi --lib -- -C link-arg=/DEBUG:NONE
            $buildCode = $LASTEXITCODE
            $sw.Stop()
            if ($buildCode -ne 0) {
                throw "Menyoo DX12 build failed with exit code $buildCode."
            }
            if (-not (Test-Path -LiteralPath $builtDll -PathType Leaf)) {
                throw "Build succeeded but $builtDll was not found."
            }
            $dllItem = Get-Item -LiteralPath $builtDll
            Write-Ok ("Built MenyooDX12.dll ({0:N1} MB) in {1}s" -f ($dllItem.Length / 1MB), [int]$sw.Elapsed.TotalSeconds)
        } finally {
            if ($null -eq $prevRvas) { Remove-Item Env:MENYOO_EMBED_RVAS_PATH -ErrorAction SilentlyContinue } else { $env:MENYOO_EMBED_RVAS_PATH = $prevRvas }
            if ($null -eq $prevNames) { Remove-Item Env:MENYOO_EMBED_NAMES_PATH -ErrorAction SilentlyContinue } else { $env:MENYOO_EMBED_NAMES_PATH = $prevNames }
            Pop-Location
        }
    }

    Write-Step 'Installing MenyooDX12.dll and menyooStuff into XSEmu VODKA'
    foreach ($vDir in $vodkaDirs) {
        $modsDir = Join-Path $vDir 'mods'
        $stuffDir = Join-Path $vDir 'menyooStuff'
        $destDll = Join-Path $modsDir 'MenyooDX12.dll'

        if ($PSCmdlet.ShouldProcess($vDir, "Install MenyooDX12.dll ($menyooTag) and menyooStuff")) {
            New-Item -ItemType Directory -Force -Path $modsDir, $stuffDir | Out-Null
            foreach ($sub in @('languages', 'scripts', 'Outfits', 'Vehicles', 'Loadouts', 'Spooner', 'Maps', 'plugins', 'Headers', 'Previews', 'Sounds', 'Fonts', 'Screenshots')) {
                New-Item -ItemType Directory -Force -Path (Join-Path $stuffDir $sub) | Out-Null
            }

            Copy-Item -LiteralPath $builtDll -Destination $destDll -Force

            $srcLangs = Join-Path $menyooSrcDir 'config\languages'
            if (Test-Path -LiteralPath $srcLangs) {
                Copy-Item -Path (Join-Path $srcLangs '*') -Destination (Join-Path $stuffDir 'languages') -Recurse -Force
            }
            $srcScripts = Join-Path $menyooSrcDir 'config\scripts'
            if (Test-Path -LiteralPath $srcScripts) {
                Copy-Item -Path (Join-Path $srcScripts '*') -Destination (Join-Path $stuffDir 'scripts') -Recurse -Force
            }

            $dstRvas = Join-Path $stuffDir 'rvas.json'
            if ((Resolve-Path -LiteralPath $dataFiles.RvasPath).Path -ine $dstRvas) {
                Copy-Item -LiteralPath $dataFiles.RvasPath -Destination $dstRvas -Force
            }
            if ($dataFiles.NamesPath) {
                $dstNames = Join-Path $stuffDir 'names.json'
                if ((Resolve-Path -LiteralPath $dataFiles.NamesPath).Path -ine $dstNames) {
                    Copy-Item -LiteralPath $dataFiles.NamesPath -Destination $dstNames -Force
                }
            }

            Set-Content -LiteralPath (Join-Path $stuffDir 'install_mode.txt') -Value 'both' -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $stuffDir 'version.txt') -Value $menyooTag -Encoding UTF8

            # Seed menyooConfig.ini on fresh install with open_key = 119 (F8) and fp_pad_toggle = true,
            # and fix existing configs still bound to F7 (118) so Menyoo does not clash with VODKA's F7 first-person key.
            $cfgFile = Join-Path $stuffDir 'menyooConfig.ini'
            $exampleCfg = Join-Path $menyooSrcDir 'config\menyooConfig.example.ini'
            if (-not (Test-Path -LiteralPath $cfgFile) -and (Test-Path -LiteralPath $exampleCfg)) {
                $cfgText = Get-Content -LiteralPath $exampleCfg -Raw -Encoding UTF8
                $cfgText = [regex]::Replace($cfgText, '(?m)^open_key\s*=.*$', 'open_key = 119')
                $cfgText = [regex]::Replace($cfgText, '(?m)^fp_pad_toggle\s*=.*$', 'fp_pad_toggle = true')
                Set-Content -LiteralPath $cfgFile -Value $cfgText -Encoding UTF8
                Write-Ok 'Created menyooConfig.ini with open_key = F8 (119) and fp_pad_toggle = true (avoids VODKA F7 clash).'
            } elseif (Test-Path -LiteralPath $cfgFile) {
                $cfgText = Get-Content -LiteralPath $cfgFile -Raw -Encoding UTF8
                if ($cfgText -match '(?mi)^open_key\s*=\s*(118|F7)\s*$') {
                    $cfgText = [regex]::Replace($cfgText, '(?mi)^open_key\s*=\s*(118|F7)\s*$', 'open_key = 119')
                    Set-Content -LiteralPath $cfgFile -Value $cfgText -Encoding UTF8 -NoNewline
                    Write-Ok 'Updated existing menyooConfig.ini open_key from F7 (118) -> F8 (119) to avoid clashing with VODKA F7.'
                }
            }

            Write-Ok "Installed Menyoo DX12 ($menyooTag) -> $destDll"
        }
    }

    Write-Host ''
    Write-Ok "Menyoo DX12 ($menyooTag) is built and installed for XSEmu VODKA!"
    Write-Host '  In-game controls (launch VODKA via XSEmu as usual):' -ForegroundColor Cyan
    Write-Host '    - Open / Close menu : F8  (or RB + D-Pad Down / R1 + D-Pad Down on controller)' -ForegroundColor White
    Write-Host '    - First Person      : F7 (VODKA) or D-Pad Down + RS (controller Native FP)' -ForegroundColor White
    Write-Host '    - Navigate          : Arrow keys / Numpad 8 2 4 6  (or D-Pad on controller)' -ForegroundColor White
    Write-Host '    - Online Co-Op      : Inside Menyoo -> Online (works with Darner & Menyoo friends)' -ForegroundColor White
    Write-Host '    - Note              : XSEmu''s Mods tab will still show 0 mods (normal; VODKA loads mods\MenyooDX12.dll directly).' -ForegroundColor DarkGray
}

function Show-Help {
    Write-Banner "Darner Manager v$ScriptVersion - Commands"
    Write-Host '  darner                Interactive menu (default when double-clicking Darner.cmd)'
    Write-Host '  darner play           Launch Darner against your game folder'
    Write-Host '  darner preload        Precompile shaders ahead of time (--used or --all)'
    Write-Host '  darner install        Full new-PC setup (extract & delete zips, NVIDIA driver, prereqs, latest release build, PATH)'
    Write-Host '  darner update         Pull latest tagged release of Darner + check NVIDIA driver + rebuild'
    Write-Host '  darner compile        Rebuild Darner from source and verify runtime files'
    Write-Host '  darner download       Download game archive URLs into ~/Downloads (resumable)'
    Write-Host '  darner driver         Check and update NVIDIA GeForce Game Ready Driver'
    Write-Host '  darner xsemu-install  Install/update XSEmu Launcher + Desktop shortcut + back up/migrate Darner saves'
    Write-Host '  darner xsemu          Launch XSEmu Launcher'
    Write-Host '  darner migrate-saves  Two-way save sync between Darner and installed XSEmu runners (checks newer/changed files)'
    Write-Host '  darner menyoo-install Build Menyoo DX12 (Trainer + Co-Op) from source and install into XSEmu VODKA'
    Write-Host ''
    Write-Host '  Optional flags: -BuildProfile diag | -KeepZips | -RunTests | -SkipDriverCheck | -WhatIf'
    Write-Host ''
}

function Show-InteractiveMenu {
    while ($true) {
        $builtExe = Get-BuiltExePath
        $isBuilt = Test-Path -LiteralPath $builtExe
        $gameCheck = Test-GameFolder -Path $script:Config.GameDir
        $xsemuExe = Find-XSEmuExe
        $hasXSEmu = ($null -ne $xsemuExe)

        Write-Banner "Darner Manager v$ScriptVersion"
        Write-Host ("  Darner binary : {0}" -f $(if ($isBuilt) { $builtExe } else { 'Not built yet (pick [2] Install)' })) -ForegroundColor $(if ($isBuilt) { 'Green' } else { 'Yellow' })
        Write-Host ("  Game folder   : {0}" -f $(if ($gameCheck.Valid) { $script:Config.GameDir } else { 'Not ready yet (pick [2] Install)' })) -ForegroundColor $(if ($gameCheck.Valid) { 'Green' } else { 'Yellow' })
        Write-Host ("  XSEmu Launcher: {0}" -f $(if ($hasXSEmu) { $xsemuExe } else { 'Not installed yet (pick [8] Install XSEmu)' })) -ForegroundColor $(if ($hasXSEmu) { 'Green' } else { 'DarkGray' })
        Write-Host ''
        Write-Host '  [1] Play Darner' -ForegroundColor White
        Write-Host '  [2] Install / Full New-PC Setup' -ForegroundColor White
        Write-Host '  [3] Update Darner (Latest Release + NVIDIA Driver)' -ForegroundColor White
        Write-Host '  [4] Compile / Rebuild from Source' -ForegroundColor White
        Write-Host '  [5] Download Game Archives (Resumable)' -ForegroundColor White
        Write-Host '  [6] Check / Update NVIDIA Driver' -ForegroundColor White
        Write-Host '  [7] Preload Shaders (Faster First Load)' -ForegroundColor White
        Write-Host '  [8] Install / Update XSEmu Launcher (+ Desktop Shortcut & Save Backup)' -ForegroundColor Cyan
        Write-Host '  [9] Launch XSEmu Launcher' -ForegroundColor Cyan
        Write-Host '  [M] Sync Saves Two-Way: Darner <-> XSEmu Runners (VODKA)' -ForegroundColor Cyan
        Write-Host '  [T] Build & Install Menyoo DX12 (Trainer + Co-Op) for VODKA' -ForegroundColor Cyan
        Write-Host '  [Q] Quit' -ForegroundColor Gray
        Write-Host ''

        $choice = (Read-Host 'Choose an option [1-9, M, T, Q]').Trim().ToUpperInvariant()
        try {
            switch ($choice) {
                '1' { Invoke-PlayPath }
                '2' { Invoke-InstallPath }
                '3' { Invoke-UpdatePath }
                '4' { Invoke-CompilePath -Standalone }
                '5' { Invoke-DownloadGameArchives -Standalone }
                '6' {
                    Write-Banner 'NVIDIA Driver Check'
                    Invoke-NvidiaDriverCheck
                }
                '7' { Invoke-PreloadPath }
                '8' { Invoke-InstallXSEmuPath }
                '9' { Invoke-LaunchXSEmuPath }
                'M' { Invoke-MigrateDarnerSavesToXSEmu -Standalone }
                'T' { Invoke-InstallMenyooPath }
                'Q' { return }
                default { Write-Warn "Unknown option '$choice'. Enter 1-9, M, T, or Q." }
            }
        } catch {
            Write-Host ''
            Write-Host ("  [ERROR] {0}" -f $_.Exception.Message) -ForegroundColor Red
        }

        Write-Host ''
        $null = Read-Host 'Press Enter to return to the menu'
    }
}

# ===========================================================================
# Main Entrypoint (automatic GitHub self-update + guaranteed pause-on-exit)
# ===========================================================================
$exitCode = 0
try {
    # Automatically check GitHub for a newer manager script on every run.
    if (Invoke-SelfUpdate -Quiet) {
        Invoke-RelaunchSelf
    }

    # Ensure Desktop shortcut & PATH shim exist right away so users can relaunch easily even if setup is interrupted.
    if (-not $SkipPathInstall -and -not $WhatIfPreference) {
        $desktopLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Darner.lnk'
        if (-not (Test-Path -LiteralPath $desktopLnk)) {
            Install-DarnerPathShim -Quiet
        }
    }

    switch ($Action) {
        'menu' {
            if ($NonInteractive) {
                Show-Help
            } else {
                Show-InteractiveMenu
            }
        }
        'install'  { Invoke-InstallPath }
        'compile'  { Invoke-CompilePath -Standalone }
        'update'   { Invoke-UpdatePath }
        'play'     { Invoke-PlayPath }
        'preload'  { Invoke-PreloadPath }
        'download' { Invoke-DownloadGameArchives -Standalone }
        'driver'   {
            Write-Banner 'NVIDIA Driver Check'
            Invoke-NvidiaDriverCheck
        }
        'xsemu-install'  { Invoke-InstallXSEmuPath }
        'xsemu'          { Invoke-LaunchXSEmuPath }
        'migrate-saves'  { Invoke-MigrateDarnerSavesToXSEmu -Standalone }
        'menyoo-install' { Invoke-InstallMenyooPath }
        'help'           { Show-Help }
    }

    if ($script:Warnings.Count -gt 0 -and $Action -ne 'menu') {
        Write-Host 'Notes / Warnings:' -ForegroundColor Yellow
        foreach ($w in $script:Warnings) {
            Write-Host "  - $w" -ForegroundColor Yellow
        }
        Write-Host ''
    }
} catch {
    $exitCode = 1
    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Red
    Write-Host ("  ERROR: {0}" -f $_.Exception.Message) -ForegroundColor Red
    Write-Host '============================================================' -ForegroundColor Red
    Write-Host ''
} finally {
    if (Test-Path -LiteralPath $script:TempDir) {
        Remove-Item -LiteralPath $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($PauseOnExit -and -not $NonInteractive -and $Action -ne 'menu') {
        Write-Host ''
        $null = Read-Host 'Press Enter to close this window'
    }
}

exit $exitCode
