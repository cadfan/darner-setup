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
      -Action preload  : Precompile shaders ahead of time (--used or --all).
      -Action download : Download game archives to ~/Downloads (resumable, with progress bar).
      -Action driver   : Check and update the NVIDIA GeForce Game Ready Driver.
      -Action menu     : Interactive menu (default when double-clicked or called with no action).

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
    [ValidateSet('menu', 'install', 'compile', 'update', 'play', 'preload', 'download', 'driver', 'help')]
    [string]$Action = 'menu',

    [string]$InstallDir = '',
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
$ScriptVersion = '1.2.4'
$DefaultScriptRepo = 'https://raw.githubusercontent.com/cadfan/darner-setup/main'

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

    $argsList = @('preload', $modeFlag, $check.Exe)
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

function Show-Help {
    Write-Banner "Darner Manager v$ScriptVersion - Commands"
    Write-Host '  darner             Interactive menu (default when double-clicking Darner.cmd)'
    Write-Host '  darner play        Launch Darner against your game folder'
    Write-Host '  darner preload     Precompile shaders ahead of time (--used or --all)'
    Write-Host '  darner install     Full new-PC setup (extract & delete zips, NVIDIA driver, prereqs, latest release build, PATH)'
    Write-Host '  darner update      Pull latest tagged release of Darner + check NVIDIA driver + rebuild'
    Write-Host '  darner compile     Rebuild Darner from source and verify runtime files'
    Write-Host '  darner download    Download game archive URLs into ~/Downloads (resumable)'
    Write-Host '  darner driver      Check and update NVIDIA GeForce Game Ready Driver'
    Write-Host ''
    Write-Host '  Optional flags: -BuildProfile diag | -KeepZips | -RunTests | -SkipDriverCheck | -WhatIf'
    Write-Host ''
}

function Show-InteractiveMenu {
    while ($true) {
        $builtExe = Get-BuiltExePath
        $isBuilt = Test-Path -LiteralPath $builtExe
        $gameCheck = Test-GameFolder -Path $script:Config.GameDir

        Write-Banner "Darner Manager v$ScriptVersion"
        Write-Host ("  Darner binary : {0}" -f $(if ($isBuilt) { $builtExe } else { 'Not built yet (pick [2] Install)' })) -ForegroundColor $(if ($isBuilt) { 'Green' } else { 'Yellow' })
        Write-Host ("  Game folder   : {0}" -f $(if ($gameCheck.Valid) { $script:Config.GameDir } else { 'Not ready yet (pick [2] Install)' })) -ForegroundColor $(if ($gameCheck.Valid) { 'Green' } else { 'Yellow' })
        Write-Host ''
        Write-Host '  [1] Play Darner' -ForegroundColor White
        Write-Host '  [2] Install / Full New-PC Setup' -ForegroundColor White
        Write-Host '  [3] Update Darner (Latest Release + NVIDIA Driver)' -ForegroundColor White
        Write-Host '  [4] Compile / Rebuild from Source' -ForegroundColor White
        Write-Host '  [5] Download Game Archives (Resumable)' -ForegroundColor White
        Write-Host '  [6] Check / Update NVIDIA Driver' -ForegroundColor White
        Write-Host '  [7] Preload Shaders (Faster First Load)' -ForegroundColor White
        Write-Host '  [Q] Quit' -ForegroundColor Gray
        Write-Host ''

        $choice = (Read-Host 'Choose an option [1-7, Q]').Trim().ToUpperInvariant()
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
                'Q' { return }
                default { Write-Warn "Unknown option '$choice'. Enter 1-7 or Q." }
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
        'help'     { Show-Help }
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
