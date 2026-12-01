#Requires -Version 7.0
<#
.SYNOPSIS
    Validates the local toolchain, then runs the BMI Health Tracker three-tier app on localhost.

.DESCRIPTION
    Idempotent: safe to run repeatedly. Every run re-validates and only does the work that is missing.

      1. Validates prerequisites (PowerShell, Docker, Node.js, npm, Git, ngrok) and the project layout.
      2. Starts Docker Desktop if the daemon is not running.
      3. Creates or starts the PostgreSQL 15 container 'bmi-db' (volume 'bmi-db-data'),
         verifies the password and applies the schema migration if the table is missing.
      4. Writes app\backend\.env (managed keys only; other keys are preserved).
      5. Installs npm dependencies when they are missing or outdated.
      6. Starts the backend (:3000) and the frontend (:5173) as background processes with logs in .run\.
      7. Verifies the stack end to end (database -> API -> frontend proxy).
      8. Optionally publishes the frontend with ngrok (-Expose).

    The password is resolved in this order: -Password, $env:BMI_DB_PASSWORD, the existing
    app\backend\.env, then an interactive prompt.

.PARAMETER Password
    Database password for the 'bmi_user' role. A SecureString is preferred; a plain string is accepted.
    Requirements: 8 to 128 printable ASCII characters, no spaces.

.PARAMETER Expose
    Also start an ngrok tunnel to the frontend (http://localhost:5173) and print the public URL.

.PARAMETER ResetDatabase
    Deletes the 'bmi-db' container and the 'bmi-db-data' volume (all data) before starting.
    Needed only when the volume was created with a different password. Prompts for confirmation.

.PARAMETER DbPort
    Host port for PostgreSQL. Default 5432. Change it when a local PostgreSQL already uses 5432.

.PARAMETER Stop
    Stops the backend, frontend and ngrok processes that this script started.

.PARAMETER StopDatabase
    With -Stop: also stops the database container (data is kept).

.PARAMETER RemoveData
    With -Stop: also deletes the database container and volume (all data). Prompts for confirmation.

.PARAMETER ProjectRoot
    Folder that contains 'app\'. Defaults to the folder of this script.

.EXAMPLE
    .\Start-BmiApp.ps1 -Password (Read-Host -AsSecureString 'DB password')

.EXAMPLE
    .\Start-BmiApp.ps1 -Password 'S3cretPass' -Expose

.EXAMPLE
    .\Start-BmiApp.ps1 -Stop -StopDatabase
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Start')]
param(
    [Parameter(ParameterSetName = 'Start')]
    [ValidateScript({ $_ -is [string] -or $_ -is [securestring] }, ErrorMessage = 'Password must be a string or a SecureString.')]
    [object]$Password,

    [Parameter(ParameterSetName = 'Start')]
    [switch]$Expose,

    [Parameter(ParameterSetName = 'Start')]
    [switch]$ResetDatabase,

    [Parameter(ParameterSetName = 'Start')]
    [ValidateRange(1024, 65535)]
    [int]$DbPort = 5432,

    [Parameter(ParameterSetName = 'Stop', Mandatory)]
    [switch]$Stop,

    [Parameter(ParameterSetName = 'Stop')]
    [switch]$StopDatabase,

    [Parameter(ParameterSetName = 'Stop')]
    [switch]$RemoveData,

    [string]$ProjectRoot = $PSScriptRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

# ---------------------------------------------------------------- constants
$ContainerName = 'bmi-db'
$VolumeName    = 'bmi-db-data'
$DbUser        = 'bmi_user'
$DbName        = 'bmi_health'
$PostgresImage = 'postgres:15'
$BackendPort   = 3000    # fixed: the Vite proxy in vite.config.js targets this port
$FrontendPort  = 5173    # fixed: vite.config.js and the ngrok tunnel use this port
$ManagedEnvKeys = @('PORT', 'NODE_ENV', 'DATABASE_URL', 'FRONTEND_URL')

$script:StartedThisRun = [System.Collections.Generic.List[int]]::new()
$script:SavedEnv       = @{}
$script:Cmdlet         = $PSCmdlet

# ---------------------------------------------------------------- output helpers
function Write-Step([string]$Message) { Write-Host "`n==> $Message" -ForegroundColor Cyan }
function Write-Ok([string]$Message)   { Write-Host "    [OK]   $Message" -ForegroundColor Green }
function Write-Info([string]$Message) { Write-Host "    [..]   $Message" -ForegroundColor Gray }
function Write-Warn([string]$Message) { Write-Host "    [WARN] $Message" -ForegroundColor Yellow }

# ---------------------------------------------------------------- generic helpers
function Invoke-Native {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$File,
        [Parameter(Position = 1)][string[]]$Arguments = @(),
        [string]$InputText,
        [switch]$AllowFailure
    )
    $global:LASTEXITCODE = 0
    try {
        $output = if ($PSBoundParameters.ContainsKey('InputText')) {
            $InputText | & $File @Arguments 2>&1
        } else {
            & $File @Arguments 2>&1
        }
    } catch {
        if ($AllowFailure) { return [pscustomobject]@{ ExitCode = -1; Output = $_.Exception.Message } }
        throw "Could not run '$File': $($_.Exception.Message)"
    }
    $code = $LASTEXITCODE
    $text = (($output | ForEach-Object { "$_" }) -join "`n").Trim()
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "'$File $($Arguments -join ' ')' failed with exit code ${code}: $text"
    }
    [pscustomobject]@{ ExitCode = $code; Output = $text }
}

function Wait-Until {
    param(
        [Parameter(Mandatory)][scriptblock]$Condition,
        [Parameter(Mandatory)][int]$TimeoutSec,
        [int]$IntervalSec = 1,
        [scriptblock]$Abort
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (& $Condition) { return $true }
        if ($Abort -and (& $Abort)) { return $false }
        Start-Sleep -Seconds $IntervalSec
    }
    return $false
}

function Invoke-Probe {
    param([Parameter(Mandatory)][string]$Uri, [int]$TimeoutSec = 3)
    try {
        Invoke-WebRequest -Uri $Uri -TimeoutSec $TimeoutSec -SkipHttpErrorCheck -ErrorAction Stop
    } catch {
        $null
    }
}

function Get-PortOwner {
    param([Parameter(Mandatory)][int]$Port)
    $conn = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $conn) { return $null }
    $proc = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Port      = $Port
        ProcessId = $conn.OwningProcess
        Name      = if ($proc) { $proc.ProcessName } else { 'unknown' }
    }
}

function Get-LogTail {
    param([string[]]$Path, [int]$Lines = 15)
    $chunks = foreach ($p in $Path) {
        if (Test-Path -LiteralPath $p) {
            $tail = Get-Content -LiteralPath $p -Tail $Lines -ErrorAction SilentlyContinue
            if ($tail) { "--- $(Split-Path $p -Leaf) ---`n" + ($tail -join "`n") }
        }
    }
    if ($chunks) { $chunks -join "`n" } else { '(no log output)' }
}

function ConvertTo-PlainText([securestring]$Secure) {
    [System.Net.NetworkCredential]::new('', $Secure).Password
}

# ---------------------------------------------------------------- run-state (tracked processes)
function Get-RunState {
    if (Test-Path -LiteralPath $script:StateFile) {
        try { return Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json -AsHashtable } catch { }
    }
    @{}
}

function Save-RunState([hashtable]$State) {
    New-Item -ItemType Directory -Path $script:RunDir -Force | Out-Null
    $State | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:StateFile -Encoding utf8NoBOM
}

function Test-Tracked($Entry) {
    if (-not $Entry) { return $false }
    $proc = Get-Process -Id ([int]$Entry.ProcessId) -ErrorAction SilentlyContinue
    if (-not $proc) { return $false }
    try {
        $delta = [math]::Abs($proc.StartTime.ToUniversalTime().Ticks - [long]$Entry.StartTicks)
        return ($delta -lt [TimeSpan]::FromSeconds(3).Ticks)
    } catch { return $false }
}

function Stop-ProcessTree([int]$ProcessId) {
    & taskkill.exe /PID $ProcessId /T /F *> $null
}

function Stop-Tracked {
    param([Parameter(Mandatory)][string]$Name)
    $state = Get-RunState
    if ($state.ContainsKey($Name)) {
        if (Test-Tracked $state[$Name]) {
            Stop-ProcessTree ([int]$state[$Name].ProcessId)
            Write-Ok "Stopped $Name (PID $($state[$Name].ProcessId))"
        }
        $state.Remove($Name)
        Save-RunState $state
    }
}

function Start-Managed {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$WorkingDirectory
    )
    New-Item -ItemType Directory -Path $script:RunDir -Force | Out-Null
    $out = Join-Path $script:RunDir "$Name.out.log"
    $err = Join-Path $script:RunDir "$Name.err.log"
    Remove-Item -LiteralPath $out, $err -Force -ErrorAction SilentlyContinue

    $proc = Start-Process -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory `
        -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $script:StartedThisRun.Add($proc.Id)

    $state = Get-RunState
    $state[$Name] = @{ ProcessId = $proc.Id; StartTicks = $proc.StartTime.ToUniversalTime().Ticks }
    Save-RunState $state

    [pscustomobject]@{ Process = $proc; OutLog = $out; ErrLog = $err }
}

# ---------------------------------------------------------------- prerequisites
function Get-ToolVersion {
    param([Parameter(Mandatory)][string]$Command, [string[]]$VersionArgs = @('--version'))
    $cmd = Get-Command $Command -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { return $null }
    $res = Invoke-Native $cmd.Source $VersionArgs -AllowFailure
    if ($res.ExitCode -ne 0 -or $res.Output -notmatch '(\d+)\.(\d+)(?:\.(\d+))?') { return [pscustomobject]@{ Version = $null; Raw = $res.Output; Path = $cmd.Source } }
    $patch = if ($Matches[3]) { $Matches[3] } else { '0' }
    [pscustomobject]@{ Version = [version]"$($Matches[1]).$($Matches[2]).$patch"; Raw = $res.Output; Path = $cmd.Source }
}

function Test-Prerequisites {
    Write-Step 'Validating prerequisites'

    if (-not $IsWindows) { throw 'This script supports Windows only (it uses Docker Desktop, Get-NetTCPConnection and taskkill).' }
    Write-Ok "PowerShell $($PSVersionTable.PSVersion)"

    $requirements = @(
        @{ Name = 'Docker'; Command = 'docker'; Min = [version]'20.10.0'; Required = $true;  Hint = 'Install Docker Desktop: winget install --id Docker.DockerDesktop -e' }
        @{ Name = 'Node.js'; Command = 'node';  Min = [version]'18.0.0';  Required = $true;  Hint = 'Install Node.js LTS: winget install --id OpenJS.NodeJS.LTS -e' }
        @{ Name = 'npm';     Command = 'npm.cmd'; Min = [version]'7.0.0';   Required = $true;  Hint = 'npm ships with Node.js; reinstall Node.js.' }
        @{ Name = 'Git';     Command = 'git';   Min = [version]'2.20.0';  Required = $false; Hint = 'Install Git: winget install --id Git.Git -e' }
        @{ Name = 'ngrok';   Command = 'ngrok'; Min = [version]'3.0.0';   Required = [bool]$Expose; Hint = 'Install ngrok: winget install --id Ngrok.Ngrok -e' }
    )

    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($r in $requirements) {
        $tool = Get-ToolVersion -Command $r.Command
        if (-not $tool) {
            $msg = "$($r.Name) not found. $($r.Hint)"
            if ($r.Required) { $failures.Add($msg); Write-Host "    [FAIL] $msg" -ForegroundColor Red } else { Write-Warn $msg }
        } elseif (-not $tool.Version) {
            Write-Warn "$($r.Name): could not read the version from '$($tool.Raw)'."
        } elseif ($tool.Version -lt $r.Min) {
            $msg = "$($r.Name) $($tool.Version) is older than the minimum $($r.Min). $($r.Hint)"
            if ($r.Required) { $failures.Add($msg); Write-Host "    [FAIL] $msg" -ForegroundColor Red } else { Write-Warn $msg }
        } else {
            Write-Ok "$($r.Name) $($tool.Version)"
        }
    }
    if ($failures.Count -gt 0) { throw "Prerequisites missing:`n  - $($failures -join "`n  - ")" }
}

function Test-ProjectLayout {
    Write-Step 'Validating project layout'
    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) { throw "ProjectRoot '$ProjectRoot' does not exist." }
    $script:Root = (Resolve-Path -LiteralPath $ProjectRoot).Path

    $script:BackendDir   = Join-Path $script:Root 'app\backend'
    $script:FrontendDir  = Join-Path $script:Root 'app\frontend'
    $script:MigrationSql = Join-Path $script:Root 'app\database\migrations\001_create_measurements.sql'
    $script:EnvFile      = Join-Path $script:BackendDir '.env'
    $script:RunDir       = Join-Path $script:Root '.run'
    $script:StateFile    = Join-Path $script:RunDir 'state.json'

    $required = @(
        (Join-Path $script:BackendDir 'package.json'),
        (Join-Path $script:BackendDir 'src\server.js'),
        (Join-Path $script:FrontendDir 'package.json'),
        (Join-Path $script:FrontendDir 'vite.config.js'),
        $script:MigrationSql
    )
    $missing = $required | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) }
    if ($missing) {
        throw "ProjectRoot '$script:Root' is not the folder that contains 'app\'. Missing:`n  - $($missing -join "`n  - ")"
    }
    Write-Ok "Project root: $script:Root"
}

# ---------------------------------------------------------------- password and .env
function Test-DbPasswordFormat([string]$Value) {
    if ($Value.Length -lt 8 -or $Value.Length -gt 128) { return 'must be 8 to 128 characters long' }
    if ($Value -notmatch '^[\x21-\x7E]+$') { return 'may only contain printable ASCII characters and no spaces' }
    $null
}

function Get-EnvFilePassword {
    if (-not (Test-Path -LiteralPath $script:EnvFile)) { return $null }
    foreach ($line in Get-Content -LiteralPath $script:EnvFile) {
        if ($line -match '^\s*DATABASE_URL\s*=\s*postgres(?:ql)?://([^:/@]+):([^@]*)@') {
            if ([uri]::UnescapeDataString($Matches[1]) -eq $DbUser -and $Matches[2]) {
                return [uri]::UnescapeDataString($Matches[2])
            }
        }
    }
    $null
}

function Resolve-DbPassword {
    $plain = $null; $source = $null
    if ($null -ne $Password -and "$Password" -ne '') {
        $plain  = if ($Password -is [securestring]) { ConvertTo-PlainText $Password } else { [string]$Password }
        $source = '-Password parameter'
    } elseif ($env:BMI_DB_PASSWORD) {
        $plain = $env:BMI_DB_PASSWORD; $source = 'BMI_DB_PASSWORD environment variable'
    } else {
        $fromEnvFile = Get-EnvFilePassword
        if ($fromEnvFile) { $plain = $fromEnvFile; $source = 'existing app\backend\.env' }
    }

    if (-not $plain) {
        if ([Console]::IsInputRedirected -or -not [Environment]::UserInteractive) {
            throw 'No database password supplied. Pass -Password, or set BMI_DB_PASSWORD, in non-interactive sessions.'
        }
        $plain  = ConvertTo-PlainText (Read-Host -AsSecureString 'Choose the database password (8+ characters, no spaces)')
        $source = 'prompt'
    }

    $problem = Test-DbPasswordFormat $plain
    if ($problem) { throw "Invalid database password ($source): it $problem." }
    Write-Ok "Database password accepted (source: $source)"
    $plain
}

function Update-EnvFile {
    param([Parameter(Mandatory)][string]$PlainPassword)
    $encoded = [uri]::EscapeDataString($PlainPassword)
    $managed = [ordered]@{
        PORT         = "$BackendPort"
        NODE_ENV     = 'development'
        DATABASE_URL = "postgresql://${DbUser}:${encoded}@127.0.0.1:${DbPort}/${DbName}"
        FRONTEND_URL = "http://localhost:$FrontendPort"
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    $seen  = @{}
    $old   = $null
    if (Test-Path -LiteralPath $script:EnvFile) {
        $old = (Get-Content -LiteralPath $script:EnvFile -Raw) -replace "`r`n", "`n"
        foreach ($line in ($old -split "`n")) {
            if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=' -and $managed.Contains($Matches[1])) {
                if (-not $seen.ContainsKey($Matches[1])) {
                    $lines.Add("$($Matches[1])=$($managed[$Matches[1]])"); $seen[$Matches[1]] = $true
                }
            } else { $lines.Add($line) }
        }
        while ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
    }
    foreach ($k in $managed.Keys) { if (-not $seen.ContainsKey($k)) { $lines.Add("$k=$($managed[$k])") } }
    $new = ($lines -join "`n") + "`n"

    if ($old -ne $new) {
        [System.IO.File]::WriteAllText($script:EnvFile, $new, [System.Text.UTF8Encoding]::new($false))
        Write-Ok 'Wrote app\backend\.env'
        return $true
    }
    Write-Ok 'app\backend\.env is already up to date'
    return $false
}

# ---------------------------------------------------------------- docker
function Find-DockerDesktopExe {
    $candidates = [System.Collections.Generic.List[string]]::new()

    foreach ($base in @($env:ProgramFiles, $env:ProgramW6432, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs")) {
        if ($base) { $candidates.Add((Join-Path $base 'Docker\Docker\Docker Desktop.exe')) }
    }
    $registryKeys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Docker Desktop',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Docker Desktop',
        'HKLM:\SOFTWARE\Docker Inc.\Docker Desktop'
    )
    foreach ($key in $registryKeys) {
        $item = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        foreach ($prop in 'InstallLocation', 'AppPath') {
            if ($item.PSObject.Properties[$prop] -and $item.$prop) { $candidates.Add((Join-Path $item.$prop 'Docker Desktop.exe')) }
        }
    }

    # docker.exe normally lives in <install>\resources\bin, so the install folder is two levels up.
    $dockerCmd = Get-Command docker.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($dockerCmd) {
        $installDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $dockerCmd.Source))
        if ($installDir) { $candidates.Add((Join-Path $installDir 'Docker Desktop.exe')) }
    }
    $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

function Start-DockerDesktopIfNeeded {
    $probe = { (Invoke-Native docker @('info', '--format', '{{.ServerVersion}}') -AllowFailure).ExitCode -eq 0 }
    if (& $probe) { Write-Ok 'Docker daemon is running'; return }

    $reason = ((Invoke-Native docker @('info') -AllowFailure).Output -split "`n" | Where-Object { $_ -match 'error|failed|cannot|connect' } | Select-Object -First 1)
    if (-not (Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue)) {
        $exe = Find-DockerDesktopExe
        if (-not $exe) {
            throw ("The Docker daemon is not reachable and Docker Desktop could not be located.`n" +
                   "  - Start your Docker engine (Docker Desktop, or the engine you use) and run this script again.`n" +
                   "  - Docker reported: $reason")
        }
        Write-Warn "Docker daemon is not running. Starting Docker Desktop from '$exe' (this can take a minute)..."
        Start-Process -FilePath $exe
    } else {
        Write-Warn 'Docker Desktop is starting; waiting for the engine...'
    }
    if (-not (Wait-Until -Condition $probe -TimeoutSec 240 -IntervalSec 3)) {
        throw 'Docker did not become ready within 4 minutes. Open Docker Desktop, wait for "Engine running", then run the script again.'
    }
    Write-Ok 'Docker daemon is running'
}

function Test-DockerReady {
    Write-Step 'Validating Docker'
    Start-DockerDesktopIfNeeded

    $osType = (Invoke-Native docker @('info', '--format', '{{.OSType}}') -AllowFailure).Output
    if ($osType -and $osType -ne 'linux') {
        throw "Docker is running in '$osType' container mode. Switch to Linux containers (Docker Desktop tray menu) and run again."
    }
    Write-Ok 'Docker is using Linux containers'

    if ((Invoke-Native docker @('image', 'inspect', $PostgresImage) -AllowFailure).ExitCode -eq 0) {
        Write-Ok "Image $PostgresImage is available locally"
    } else {
        Write-Info "Pulling image $PostgresImage"
        $pull = Invoke-Native docker @('pull', $PostgresImage) -AllowFailure
        if ($pull.ExitCode -ne 0) { throw "Could not pull '$PostgresImage'. Check the internet connection and Docker sign-in.`n$($pull.Output)" }
        Write-Ok "Image $PostgresImage pulled"
    }
}

function Get-PasswordMismatchMessage {
    "The database volume '$VolumeName' was created with a different password for '$DbUser'.`n" +
    "  - Run again with the original password, or`n" +
    "  - Run with -ResetDatabase to delete the volume and start fresh (all data is lost)."
}

function Get-ContainerInfo {
    $res = Invoke-Native docker @('inspect', '-f', '{{.State.Status}}', $ContainerName) -AllowFailure
    if ($res.ExitCode -ne 0) { return $null }
    $port = Invoke-Native docker @('inspect', '-f', '{{(index (index .HostConfig.PortBindings "5432/tcp") 0).HostPort}}', $ContainerName) -AllowFailure
    [pscustomobject]@{ Status = $res.Output; HostPort = if ($port.ExitCode -eq 0) { $port.Output } else { '' } }
}

function Get-ContainerIp {
    $ip = Invoke-Native docker @('inspect', '-f', '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}', $ContainerName) -AllowFailure
    if ($ip.ExitCode -eq 0 -and $ip.Output -match '^\d{1,3}(\.\d{1,3}){3}$') { $ip.Output } else { $null }
}

function Invoke-Psql {
    param(
        [Parameter(Mandatory)][string]$HostName,
        [Parameter(Mandatory)][string]$PlainPassword,
        [string]$Sql,
        [string]$InputText,
        [switch]$AllowFailure
    )
    $psqlArgs = @('exec')
    if ($PSBoundParameters.ContainsKey('InputText')) { $psqlArgs += '-i' }
    $psqlArgs += @('-e', 'PGPASSWORD', $ContainerName, 'psql', '-h', $HostName, '-U', $DbUser, '-d', $DbName, '-w', '-v', 'ON_ERROR_STOP=1', '-tA')
    if ($Sql) { $psqlArgs += @('-c', $Sql) }

    $env:PGPASSWORD = $PlainPassword
    try {
        if ($PSBoundParameters.ContainsKey('InputText')) {
            Invoke-Native docker $psqlArgs -InputText $InputText -AllowFailure:$AllowFailure
        } else {
            Invoke-Native docker $psqlArgs -AllowFailure:$AllowFailure
        }
    } finally {
        Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    }
}

function Remove-DatabaseResources {
    Invoke-Native docker @('rm', '-f', $ContainerName) -AllowFailure | Out-Null
    $vol = Invoke-Native docker @('volume', 'rm', '-f', $VolumeName) -AllowFailure
    if ($vol.ExitCode -ne 0) { throw "Could not remove volume '$VolumeName': $($vol.Output)" }
}

function New-DatabaseContainer {
    param([Parameter(Mandatory)][string]$PlainPassword)
    $owner = Get-PortOwner -Port $DbPort
    if ($owner) {
        throw "Port $DbPort is already in use by '$($owner.Name)' (PID $($owner.ProcessId)). Stop it, or run with -DbPort <other port>."
    }
    Write-Info "Creating container '$ContainerName' ($PostgresImage) on 127.0.0.1:$DbPort"
    $env:POSTGRES_PASSWORD = $PlainPassword
    try {
        Invoke-Native docker @(
            'run', '--name', $ContainerName, '--restart', 'unless-stopped',
            '-e', 'POSTGRES_PASSWORD', '-e', "POSTGRES_USER=$DbUser", '-e', "POSTGRES_DB=$DbName",
            '-p', "127.0.0.1:${DbPort}:5432",
            '-v', "${VolumeName}:/var/lib/postgresql/data",
            '-d', $PostgresImage
        ) | Out-Null
    } finally {
        Remove-Item Env:\POSTGRES_PASSWORD -ErrorAction SilentlyContinue
    }
}

function Initialize-Database {
    param([Parameter(Mandatory)][string]$PlainPassword)
    Write-Step 'Preparing PostgreSQL in Docker'

    if ($ResetDatabase) {
        Remove-DatabaseResources
        Write-Ok 'Removed existing database container and volume'
    }

    $info = Get-ContainerInfo
    if ($info -and $info.HostPort -and $info.HostPort -ne "$DbPort") {
        Write-Warn "Container '$ContainerName' publishes port $($info.HostPort), not $DbPort. Recreating it (the data volume is kept)."
        Invoke-Native docker @('rm', '-f', $ContainerName) | Out-Null
        $info = $null
    }

    if (-not $info) {
        New-DatabaseContainer -PlainPassword $PlainPassword
        Write-Ok "Container '$ContainerName' created"
    } else {
        switch ($info.Status) {
            'running' { Write-Ok "Container '$ContainerName' is already running" }
            'paused'  { Invoke-Native docker @('unpause', $ContainerName) | Out-Null; Write-Ok "Container '$ContainerName' resumed" }
            default {
                $owner = Get-PortOwner -Port $DbPort
                if ($owner) { throw "Port $DbPort is in use by '$($owner.Name)' (PID $($owner.ProcessId)), so '$ContainerName' cannot start. Stop it or use -DbPort." }
                Invoke-Native docker @('start', $ContainerName) | Out-Null
                Write-Ok "Container '$ContainerName' started"
            }
        }
    }

    $script:DbHost = $null
    $isReady = {
        if (-not $script:DbHost) { $script:DbHost = Get-ContainerIp }
        $script:DbHost -and ((Invoke-Native docker @('exec', $ContainerName, 'pg_isready', '-h', $script:DbHost, '-U', $DbUser, '-d', $DbName) -AllowFailure).ExitCode -eq 0)
    }
    $hasExited = { $s = Get-ContainerInfo; (-not $s) -or ($s.Status -in @('exited', 'dead')) }
    Write-Info 'Waiting for PostgreSQL to accept connections'
    if (-not (Wait-Until -Condition $isReady -TimeoutSec 90 -IntervalSec 2 -Abort $hasExited)) {
        $logs = (Invoke-Native docker @('logs', '--tail', '25', $ContainerName) -AllowFailure).Output
        throw "PostgreSQL did not become ready.`n$logs"
    }
    Write-Ok 'PostgreSQL is accepting connections'

    # Connecting through the container IP uses password (scram) authentication; the local socket would not.
    $auth = Invoke-Psql -HostName $script:DbHost -PlainPassword $PlainPassword -Sql 'SELECT 1' -AllowFailure
    if ($auth.ExitCode -ne 0) {
        if ($auth.Output -match 'password authentication failed') { throw (Get-PasswordMismatchMessage) }
        throw "Could not log in to the database: $($auth.Output)"
    }
    Write-Ok "Authenticated as '$DbUser' on database '$DbName'"

    $table = (Invoke-Psql -HostName $script:DbHost -PlainPassword $PlainPassword -Sql "SELECT to_regclass('public.measurements') IS NOT NULL").Output
    if ($table -ne 't') {
        Write-Info 'Applying migration 001_create_measurements.sql'
        $sql = Get-Content -LiteralPath $script:MigrationSql -Raw
        Invoke-Psql -HostName $script:DbHost -PlainPassword $PlainPassword -InputText $sql | Out-Null
        $table = (Invoke-Psql -HostName $script:DbHost -PlainPassword $PlainPassword -Sql "SELECT to_regclass('public.measurements') IS NOT NULL").Output
        if ($table -ne 't') { throw 'The migration ran but the table "measurements" does not exist.' }
        Write-Ok 'Table "measurements" created'
    } else {
        Write-Ok 'Table "measurements" exists'
    }
}

# ---------------------------------------------------------------- npm
function Test-DependenciesStale([string]$Directory) {
    $marker = Join-Path $Directory 'node_modules\.package-lock.json'
    $lock   = Join-Path $Directory 'package-lock.json'
    if (-not (Test-Path -LiteralPath $marker)) { return $true }
    if (Test-Path -LiteralPath $lock) {
        return ((Get-Item -LiteralPath $lock).LastWriteTimeUtc -gt (Get-Item -LiteralPath $marker).LastWriteTimeUtc)
    }
    $false
}

function Install-Dependencies {
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Label)
    $lock = Join-Path $Directory 'package-lock.json'
    if (-not (Test-DependenciesStale $Directory)) { Write-Ok "$Label dependencies are up to date"; return }

    Write-Info "Installing $Label dependencies (npm)"
    Push-Location -LiteralPath $Directory
    try {
        $npm = (Get-Command npm.cmd -ErrorAction Stop).Source
        $cmd = if (Test-Path -LiteralPath $lock) { 'ci' } else { 'install' }
        $res = Invoke-Native $npm @($cmd, '--no-audit', '--no-fund') -AllowFailure
        if ($res.ExitCode -ne 0 -and $cmd -eq 'ci') {
            Write-Warn "npm ci failed; retrying with npm install.`n$($res.Output)"
            $res = Invoke-Native $npm @('install', '--no-audit', '--no-fund') -AllowFailure
        }
        if ($res.ExitCode -ne 0) { throw "npm failed for $Label (exit $($res.ExitCode)). Check the internet connection and the registry.`n$($res.Output)" }
        Write-Ok "$Label dependencies installed"
    } finally {
        Pop-Location
    }
}

# ---------------------------------------------------------------- application processes
function Start-Backend {
    param([bool]$EnvChanged)
    $state   = Get-RunState
    $tracked = $state.ContainsKey('backend') -and (Test-Tracked $state['backend'])
    $owner   = Get-PortOwner -Port $BackendPort

    if ($tracked -and $owner -and -not $EnvChanged) { Write-Ok "Backend already running (PID $($state['backend'].ProcessId))"; return }
    if ($tracked) {
        Write-Info ($EnvChanged ? 'Restarting backend to load the new .env' : 'Backend process has no listener; restarting')
        Stop-Tracked 'backend'; Start-Sleep -Seconds 1
        $owner = Get-PortOwner -Port $BackendPort
    }
    if ($owner) {
        $health = Invoke-Probe "http://localhost:$BackendPort/health"
        if ($health -and $health.StatusCode -eq 200 -and $health.Content -match '"status"\s*:\s*"ok"') {
            Write-Warn "A backend that was not started by this script is already serving port $BackendPort; reusing it."
            if ($EnvChanged) { Write-Warn 'The .env changed. Restart that backend yourself so it picks up the new settings.' }
            return
        }
        throw "Port $BackendPort is in use by '$($owner.Name)' (PID $($owner.ProcessId)) and it is not the BMI backend. Stop it and run again."
    }

    Write-Info 'Starting backend (npm run dev)'
    $npm = (Get-Command npm.cmd -ErrorAction Stop).Source
    $svc = Start-Managed -Name 'backend' -FilePath $npm -Arguments @('run', 'dev') -WorkingDirectory $script:BackendDir

    $healthy = Wait-Until -TimeoutSec 60 -Condition {
        $r = Invoke-Probe "http://localhost:$BackendPort/health"; $r -and $r.StatusCode -eq 200
    } -Abort { $svc.Process.HasExited }
    if (-not $healthy) {
        throw "The backend did not become healthy on port $BackendPort.`n$(Get-LogTail @($svc.ErrLog, $svc.OutLog))"
    }
    Write-Ok "Backend is up: http://localhost:$BackendPort/health"
}

function Start-Frontend {
    $state   = Get-RunState
    $tracked = $state.ContainsKey('frontend') -and (Test-Tracked $state['frontend'])
    $owner   = Get-PortOwner -Port $FrontendPort

    if ($tracked -and $owner) { Write-Ok "Frontend already running (PID $($state['frontend'].ProcessId))"; return }
    if ($tracked) { Stop-Tracked 'frontend'; Start-Sleep -Seconds 1; $owner = Get-PortOwner -Port $FrontendPort }
    if ($owner) {
        $page = Invoke-Probe "http://localhost:$FrontendPort/"
        if ($page -and $page.StatusCode -eq 200 -and $page.Content -match 'id="root"') {
            Write-Warn "A frontend that was not started by this script is already serving port $FrontendPort; reusing it."
            return
        }
        throw "Port $FrontendPort is in use by '$($owner.Name)' (PID $($owner.ProcessId)) and it is not the BMI frontend. Stop it and run again."
    }

    Write-Info 'Starting frontend (npm run dev)'
    $npm = (Get-Command npm.cmd -ErrorAction Stop).Source
    $svc = Start-Managed -Name 'frontend' -FilePath $npm -Arguments @('run', 'dev', '--', '--strictPort') -WorkingDirectory $script:FrontendDir

    $ready = Wait-Until -TimeoutSec 90 -Condition {
        $r = Invoke-Probe "http://localhost:$FrontendPort/"; $r -and $r.StatusCode -eq 200
    } -Abort { $svc.Process.HasExited }
    if (-not $ready) {
        throw "The frontend did not start on port $FrontendPort.`n$(Get-LogTail @($svc.ErrLog, $svc.OutLog))"
    }
    Write-Ok "Frontend is up: http://localhost:$FrontendPort"
}

function Test-EndToEnd {
    Write-Step 'Verifying the stack end to end'
    $api = Invoke-Probe "http://localhost:$BackendPort/api/measurements" -TimeoutSec 10
    if (-not $api -or $api.StatusCode -ne 200) {
        $detail = if ($api) { "HTTP $($api.StatusCode): $($api.Content)" } else { 'no response' }
        throw "Backend -> database check failed ($detail).`n$(Get-LogTail @((Join-Path $script:RunDir 'backend.err.log'), (Join-Path $script:RunDir 'backend.out.log')))"
    }
    Write-Ok 'Backend can read from PostgreSQL (GET /api/measurements)'

    $proxied = Invoke-Probe "http://localhost:$FrontendPort/api/measurements" -TimeoutSec 10
    if (-not $proxied -or $proxied.StatusCode -ne 200) {
        $detail = if ($proxied) { "HTTP $($proxied.StatusCode)" } else { 'no response' }
        throw "Frontend -> backend proxy check failed ($detail). Check the proxy target in app\frontend\vite.config.js."
    }
    Write-Ok 'Frontend proxy reaches the backend (/api -> :3000)'
}

# ---------------------------------------------------------------- ngrok
function Get-NgrokTunnelUrl {
    $res = Invoke-Probe 'http://127.0.0.1:4040/api/tunnels'
    if (-not $res -or $res.StatusCode -ne 200) { return $null }
    try {
        $tunnels = ($res.Content | ConvertFrom-Json).tunnels
        $match = $tunnels | Where-Object { $_.config.addr -match ":$FrontendPort/?$" -and $_.public_url -like 'https://*' } | Select-Object -First 1
        if ($match) { $match.public_url } else { $null }
    } catch { $null }
}

function Start-Tunnel {
    Write-Step 'Publishing the frontend with ngrok'

    $existing = Get-NgrokTunnelUrl
    if ($existing) { Write-Ok "Tunnel already running: $existing"; return $existing }

    $ngrok = (Get-Command ngrok -ErrorAction Stop).Source
    Write-Info "Starting ngrok http $FrontendPort"
    $svc = Start-Managed -Name 'ngrok' -FilePath $ngrok -Arguments @('http', "$FrontendPort", '--log=stdout') -WorkingDirectory $script:Root

    $found = Wait-Until -TimeoutSec 30 -Condition {
        $script:TunnelUrl = Get-NgrokTunnelUrl
        if (-not $script:TunnelUrl -and (Test-Path -LiteralPath $svc.OutLog)) {
            $m = Select-String -LiteralPath $svc.OutLog -Pattern 'url=(https://\S+)' -ErrorAction SilentlyContinue | Select-Object -Last 1
            if ($m) { $script:TunnelUrl = $m.Matches[0].Groups[1].Value }
        }
        [bool]$script:TunnelUrl
    } -Abort { $svc.Process.HasExited }
    if ($found) { return $script:TunnelUrl }

    $log = Get-LogTail @($svc.OutLog, $svc.ErrLog)
    if ($log -match 'ERR_NGROK_4018|authtoken') {
        throw "ngrok is not authenticated. Run: ngrok config add-authtoken <YOUR_TOKEN>`n$log"
    }
    throw "ngrok did not report a public URL.`n$log"
}

# ---------------------------------------------------------------- preflight checks
function Test-PortsAvailable {
    Write-Step 'Checking ports'
    $state = Get-RunState
    $apps = @(
        @{ Port = $BackendPort;  Name = 'backend';  Uri = "http://localhost:$BackendPort/health"; Match = '"status"\s*:\s*"ok"' },
        @{ Port = $FrontendPort; Name = 'frontend'; Uri = "http://localhost:$FrontendPort/";       Match = 'id="root"' }
    )
    foreach ($app in $apps) {
        $owner = Get-PortOwner -Port $app.Port
        if (-not $owner) { Write-Ok "Port $($app.Port) ($($app.Name)) is free"; continue }
        if ($state.ContainsKey($app.Name) -and (Test-Tracked $state[$app.Name])) {
            Write-Ok "Port $($app.Port) ($($app.Name)) is held by the $($app.Name) this script started earlier"; continue
        }
        $probe = Invoke-Probe $app.Uri
        if ($probe -and $probe.StatusCode -eq 200 -and $probe.Content -match $app.Match) {
            Write-Warn "Port $($app.Port) already serves a BMI $($app.Name) that this script did not start; it will be reused."; continue
        }
        throw "Port $($app.Port) ($($app.Name)) is in use by '$($owner.Name)' (PID $($owner.ProcessId)). Stop it and run again."
    }

    $info  = Get-ContainerInfo
    $ours  = $info -and $info.HostPort -eq "$DbPort"
    $owner = Get-PortOwner -Port $DbPort
    if ($owner -and -not $ours) {
        throw "Port $DbPort (database) is in use by '$($owner.Name)' (PID $($owner.ProcessId)). Stop it, or run with -DbPort <other port>."
    }
    Write-Ok ($owner ? "Port $DbPort (database) is held by the existing '$ContainerName' container" : "Port $DbPort (database) is free")
}

function Test-ExistingDatabaseLogin {
    param([Parameter(Mandatory)][string]$PlainPassword)
    if ($ResetDatabase) { return }
    $info = Get-ContainerInfo
    if (-not $info -or $info.Status -ne 'running') { return }
    $ip = Get-ContainerIp
    if (-not $ip) { return }
    $login = Invoke-Psql -HostName $ip -PlainPassword $PlainPassword -Sql 'SELECT 1' -AllowFailure
    if ($login.ExitCode -eq 0) { Write-Ok "Password matches the running '$ContainerName' database"; return }
    if ($login.Output -match 'password authentication failed') { throw (Get-PasswordMismatchMessage) }
}

function Test-ResetConfirmation {
    if (-not $ResetDatabase) { return }
    if (-not $script:Cmdlet.ShouldProcess("container '$ContainerName' and volume '$VolumeName'", 'Delete (all database data is lost)')) {
        throw 'Database reset was not confirmed. Nothing was changed.'
    }
    Write-Ok 'Database reset confirmed'
}

function Test-NgrokReady {
    Write-Step 'Validating ngrok'
    $vite = Get-Content -LiteralPath (Join-Path $script:FrontendDir 'vite.config.js') -Raw
    if ($vite -match 'allowedHosts') { Write-Ok 'vite.config.js allows ngrok hosts' }
    else { Write-Warn 'vite.config.js has no server.allowedHosts entry; Vite will block the ngrok host ("Blocked request"). Add ''.ngrok-free.app'' and ''.ngrok-free.dev''.' }

    if ($env:NGROK_AUTHTOKEN) { Write-Ok 'ngrok authtoken found in NGROK_AUTHTOKEN'; return }
    $ngrok = (Get-Command ngrok -ErrorAction Stop).Source
    $check = Invoke-Native $ngrok @('config', 'check') -AllowFailure
    $path  = if ($check.Output -match '(?im)configuration file at\s+(.+?)\s*$') { $Matches[1] } else { $null }
    if ($path -and (Test-Path -LiteralPath $path)) {
        if ((Get-Content -LiteralPath $path -Raw) -match '(?im)^\s*authtoken\s*:\s*\S+') { Write-Ok 'ngrok authtoken is configured'; return }
        throw 'ngrok has no authtoken. Run: ngrok config add-authtoken <YOUR_TOKEN>'
    }
    Write-Warn 'Could not verify the ngrok authtoken; if the tunnel fails, run: ngrok config add-authtoken <YOUR_TOKEN>'
}

function Test-NpmNetwork {
    Write-Step 'Checking dependencies'
    $stale = (Test-DependenciesStale $script:BackendDir) -or (Test-DependenciesStale $script:FrontendDir)
    if (-not $stale) { Write-Ok 'npm dependencies are installed; no download needed'; return }
    if (Invoke-Probe 'https://registry.npmjs.org/' -TimeoutSec 8) { Write-Ok 'npm registry is reachable' }
    else { Write-Warn 'npm dependencies must be installed but the npm registry is not reachable; check the network or proxy.' }
}

# ---------------------------------------------------------------- stop mode
function Invoke-StopMode {
    Write-Step 'Stopping local processes'
    foreach ($name in 'ngrok', 'frontend', 'backend') { Stop-Tracked $name }
    Write-Ok 'Tracked processes stopped'

    if ($RemoveData) {
        Start-DockerDesktopIfNeeded
        if ($script:Cmdlet.ShouldProcess("container '$ContainerName' and volume '$VolumeName'", 'Delete (all database data is lost)')) {
            Remove-DatabaseResources
            Write-Ok 'Database container and volume removed'
        }
    } elseif ($StopDatabase) {
        if ((Invoke-Native docker @('info') -AllowFailure).ExitCode -ne 0) {
            Write-Warn "Docker is not running, so container '$ContainerName' could not be checked (it is not running if the Docker engine is stopped)."
        } elseif (Get-ContainerInfo) {
            Invoke-Native docker @('stop', $ContainerName) | Out-Null
            Write-Ok "Container '$ContainerName' stopped (data kept)"
        } else {
            Write-Info "Container '$ContainerName' does not exist"
        }
    }
}

# ---------------------------------------------------------------- main
$completed = $false
try {
    Write-Host 'BMI Health Tracker - local runner' -ForegroundColor White

    Test-Prerequisites
    Test-ProjectLayout

    if ($PSCmdlet.ParameterSetName -eq 'Stop') {
        Invoke-StopMode
        $completed = $true
        return
    }

    # Settings inherited from the shell would override app\backend\.env (dotenv does not overwrite).
    foreach ($name in 'DATABASE_URL', 'PORT', 'NODE_ENV', 'FRONTEND_URL') {
        $current = [Environment]::GetEnvironmentVariable($name)
        if ($null -ne $current) {
            $script:SavedEnv[$name] = $current
            [Environment]::SetEnvironmentVariable($name, $null)
            Write-Warn "Ignoring `$env:$name from this shell so app\backend\.env is used."
        }
    }

    # ---- preflight: everything is validated here, before anything is created or started
    Test-DockerReady
    Test-PortsAvailable

    Write-Step 'Resolving the database password'
    $plainPassword = Resolve-DbPassword
    Test-ExistingDatabaseLogin -PlainPassword $plainPassword
    Test-ResetConfirmation

    if ($Expose) { Test-NgrokReady }
    Test-NpmNetwork

    Write-Host "`nAll checks passed. Starting the application..." -ForegroundColor Green

    # ---- execution
    Initialize-Database -PlainPassword $plainPassword

    Write-Step 'Configuring the backend'
    $envChanged = Update-EnvFile -PlainPassword $plainPassword
    $plainPassword = $null

    Write-Step 'Installing dependencies'
    Install-Dependencies -Directory $script:BackendDir  -Label 'backend'
    Install-Dependencies -Directory $script:FrontendDir -Label 'frontend'

    Write-Step 'Starting the application'
    Start-Backend -EnvChanged $envChanged
    Start-Frontend

    Test-EndToEnd

    $publicUrl = if ($Expose) { Start-Tunnel } else { $null }

    Write-Host "`nThe application is running." -ForegroundColor Green
    Write-Host "  Frontend   http://localhost:$FrontendPort"
    Write-Host "  API        http://localhost:$BackendPort/health"
    Write-Host "  Database   127.0.0.1:$DbPort  (container '$ContainerName', db '$DbName')"
    if ($publicUrl) { Write-Host "  Public URL $publicUrl  (inspector: http://127.0.0.1:4040)" -ForegroundColor Yellow }
    Write-Host "  Logs       $script:RunDir"
    Write-Host "  Stop       .\Start-BmiApp.ps1 -Stop            (add -StopDatabase to stop PostgreSQL too)"
    $completed = $true
}
catch {
    Write-Host "`n[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    if ($DebugPreference -ne 'SilentlyContinue' -or $VerbosePreference -ne 'SilentlyContinue') {
        Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    }
    $global:LASTEXITCODE = 1
}
finally {
    if (-not $completed) {
        foreach ($id in $script:StartedThisRun) { Stop-ProcessTree $id }
        if ($script:StartedThisRun.Count -gt 0 -and (Test-Path -LiteralPath $script:StateFile)) {
            Write-Warn 'Stopped the processes started by this run because it did not complete.'
            $state = Get-RunState
            foreach ($key in @($state.Keys)) { if (-not (Test-Tracked $state[$key])) { $state.Remove($key) } }
            Save-RunState $state
        }
    }
    foreach ($name in $script:SavedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $script:SavedEnv[$name]) }
    Remove-Item Env:\PGPASSWORD, Env:\POSTGRES_PASSWORD -ErrorAction SilentlyContinue
}
if (-not $completed) { exit 1 }
