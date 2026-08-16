[CmdletBinding()]
param(
  [ValidateSet('install', 'start', 'stop', 'status')]
  [string]$Command = 'status',

  [string]$WorkingDirectory,
  [string]$TtydPath,
  [string]$PowerShellPath,
  [string]$TailscalePath,
  [string]$PythonPath,
  [string]$CodexPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$stateDirectory = if ($env:REMOTE_CODEX_STATE_DIR) {
  [IO.Path]::GetFullPath($env:REMOTE_CODEX_STATE_DIR)
} else {
  Join-Path $env:LOCALAPPDATA 'remote-terminal-agent'
}
$configPath = Join-Path $stateDirectory 'windows-host.config.json'
$indexPath = Join-Path $stateDirectory 'ttyd-mobile-index.html'
$rootPort = 7681
$apiPort = 7690

function Write-JsonFile([string]$Path, [object]$Value) {
  [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
  $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
  [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
  Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Read-Config {
  if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw '尚未安装 Remote Codex Host，请先运行 Setup-RemoteCodex-Windows.ps1。'
  }
  return Get-Content -LiteralPath $configPath -Raw -Encoding utf8 | ConvertFrom-Json
}

function Resolve-File([string]$Value, [string]$Label) {
  if (-not $Value) { throw "$Label 路径为空。" }
  $path = (Resolve-Path -LiteralPath $Value -ErrorAction Stop).ProviderPath
  if (-not [IO.Path]::IsPathFullyQualified($path) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
    throw "$Label 不是有效的绝对文件路径：$path"
  }
  return [IO.Path]::GetFullPath($path)
}

function Resolve-Directory([string]$Value, [string]$Label) {
  if (-not $Value) { throw "$Label 路径为空。" }
  $path = (Resolve-Path -LiteralPath $Value -ErrorAction Stop).ProviderPath
  if (-not [IO.Path]::IsPathFullyQualified($path) -or -not (Test-Path -LiteralPath $path -PathType Container)) {
    throw "$Label 不是有效的绝对目录：$path"
  }
  return [IO.Path]::GetFullPath($path)
}

function Get-ProcessRecord([int]$ProcessId) {
  if ($ProcessId -le 0) { return $null }
  return Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue
}

function Test-OwnedRoot([object]$Config) {
  if (-not $Config) { return $false }
  $pidProperty = $Config.PSObject.Properties['rootPid']
  $ttydProperty = $Config.PSObject.Properties['ttyd']
  if (-not $pidProperty -or -not $ttydProperty -or [int]$pidProperty.Value -le 0) { return $false }
  $process = Get-ProcessRecord ([int]$pidProperty.Value)
  if (-not $process -or -not $process.ExecutablePath) { return $false }
  $actual = [IO.Path]::GetFullPath([string]$process.ExecutablePath)
  $expected = [IO.Path]::GetFullPath([string]$ttydProperty.Value)
  return $actual.Equals($expected, [StringComparison]::OrdinalIgnoreCase)
}

function Get-PortListeners([int]$Port) {
  return @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
}

function Wait-LocalPort([int]$Port, [int]$TimeoutSeconds = 15) {
  $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
  do {
    if ((Get-PortListeners $Port).Count -gt 0) { return }
    Start-Sleep -Milliseconds 150
  } while ([datetime]::UtcNow -lt $deadline)
  throw "等待本地端口 $Port 启动超时。"
}

function Set-RuntimeEnvironment([object]$Config) {
  $env:REMOTE_CODEX_STATE_DIR = $stateDirectory
  $env:REMOTE_CODEX_WORKDIR = [string]$Config.workdir
  $env:TTYD_PATH = [string]$Config.ttyd
  $env:TTYD_SHELL_PATH = [string]$Config.powershell
  $env:TAILSCALE_PATH = [string]$Config.tailscale
  $codexDirectory = Split-Path -Parent ([string]$Config.codex)
  if ($codexDirectory -and @($env:PATH -split ';') -notcontains $codexDirectory) {
    $env:PATH = "$codexDirectory;$env:PATH"
  }
}

function Get-ServeStatus([object]$Config) {
  $raw = & ([string]$Config.tailscale) serve status --json
  if ($LASTEXITCODE -ne 0) { throw '无法读取 Tailscale Serve 状态。' }
  return $raw | ConvertFrom-Json
}

function Get-ServeUrl([object]$Config) {
  $status = Get-ServeStatus $Config
  if (-not $status.Web) { return $null }
  $site = @($status.Web.PSObject.Properties.Name) | Select-Object -First 1
  if (-not $site) { return $null }
  if ($site.StartsWith('https://')) { return $site }
  return 'https://' + $site.Replace(':443', '')
}

function Assert-RootRouteAvailable([object]$Config) {
  try { $status = Get-ServeStatus $Config } catch { return }
  if (-not $status.Web) { return }
  foreach ($site in @($status.Web.PSObject.Properties.Value)) {
    $root = $site.Handlers.PSObject.Properties['/']
    if ($root -and [string]$root.Value.Proxy -notlike "*127.0.0.1:$rootPort*") {
      throw 'Tailscale Serve 根路径已被其他服务占用，拒绝覆盖。'
    }
  }
}

function Start-Root([object]$Config) {
  if (Test-OwnedRoot $Config) {
    if ((Get-PortListeners $rootPort).Count -gt 0) { return [int]$Config.rootPid }
  }
  $listeners = Get-PortListeners $rootPort
  if ($listeners.Count -gt 0) {
    throw "端口 $rootPort 已被其他进程占用，拒绝覆盖。"
  }

  $safeWorkingDirectory = [IO.Path]::GetFullPath($env:USERPROFILE)
  $escaped = ([string]$Config.workdir).Replace("'", "''")
  $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("Set-Location -LiteralPath '$escaped'"))
  $arguments = @(
    '-W', '-i', '127.0.0.1', '-p', [string]$rootPort,
    '-H', 'Tailscale-User-Login', '-P', '5',
    '-I', [string]$Config.index,
    '-t', 'fontSize=18', '-t', 'lineHeight=1.2',
    '-w', $safeWorkingDirectory,
    [string]$Config.powershell, '-NoLogo', '-NoProfile', '-NoExit', '-EncodedCommand', $encoded
  )
  $startInfo = [Diagnostics.ProcessStartInfo]::new()
  $startInfo.FileName = [string]$Config.ttyd
  $startInfo.WorkingDirectory = $safeWorkingDirectory
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  foreach ($argument in $arguments) { [void]$startInfo.ArgumentList.Add($argument) }
  $process = [Diagnostics.Process]::Start($startInfo)
  if (-not $process) { throw '无法启动根 ttyd。' }
  try {
    Wait-LocalPort $rootPort
  } catch {
    if (-not $process.HasExited) {
      & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $process.Id /T /F 2>$null | Out-Null
    }
    throw
  }
  return $process.Id
}

function Start-Host {
  $config = Read-Config
  Set-RuntimeEnvironment $config
  Assert-RootRouteAvailable $config
  $rootPid = Start-Root $config
  $config.rootPid = $rootPid
  Write-JsonFile $configPath $config

  & ([string]$config.powershell) -NoLogo -NoProfile -NonInteractive -File (Join-Path $projectRoot 'scripts\session-manager.ps1') -Command start | Out-Host
  if ($LASTEXITCODE -ne 0) { throw '会话管理器启动失败。' }
  & ([string]$config.tailscale) serve --bg --yes "http://127.0.0.1:$rootPort" | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'Tailscale Serve 根路径配置失败。' }

  $url = Get-ServeUrl $config
  [pscustomobject]@{
    ok = $true
    rootPid = $rootPid
    managerPort = $apiPort
    workdir = [string]$config.workdir
    url = $url
  }
}

function Install-Host {
  [IO.Directory]::CreateDirectory($stateDirectory) | Out-Null
  if (Test-Path -LiteralPath $configPath -PathType Leaf) {
    Stop-Host | Out-Null
  }
  $resolvedWorkdir = Resolve-Directory $WorkingDirectory '工作目录'
  $resolvedTtyd = Resolve-File $TtydPath 'ttyd'
  $resolvedPowerShell = Resolve-File $PowerShellPath 'PowerShell 7'
  $resolvedTailscale = Resolve-File $TailscalePath 'Tailscale CLI'
  $resolvedPython = Resolve-File $PythonPath 'Python'
  $resolvedCodex = Resolve-File $CodexPath 'Codex'

  & $resolvedPython -B (Join-Path $projectRoot 'scripts\build-mobile-terminal-index.py') `
    --output $indexPath `
    --ttyd $resolvedTtyd `
    --shell $resolvedPowerShell `
    --working-directory $env:USERPROFILE `
    --shell-arg=-NoLogo `
    --shell-arg=-NoProfile `
    --auto-start-root | Out-Host
  if ($LASTEXITCODE -ne 0) { throw '生成 Remote Codex 页面失败。' }

  $config = [pscustomobject]@{
    version = 1
    platform = 'windows'
    stateDir = $stateDirectory
    workdir = $resolvedWorkdir
    ttyd = $resolvedTtyd
    powershell = $resolvedPowerShell
    tailscale = $resolvedTailscale
    python = $resolvedPython
    codex = $resolvedCodex
    index = $indexPath
    rootPort = $rootPort
    apiPort = $apiPort
    rootPid = 0
  }
  Write-JsonFile $configPath $config
  Start-Host
}

function Stop-Host {
  $config = Read-Config
  Set-RuntimeEnvironment $config
  & ([string]$config.powershell) -NoLogo -NoProfile -NonInteractive -File (Join-Path $projectRoot 'scripts\session-manager.ps1') -Command stop | Out-Host
  if (Test-OwnedRoot $config) {
    & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID ([int]$config.rootPid) /T /F 2>$null | Out-Null
  }
  & ([string]$config.tailscale) serve --bg --yes --set-path / off 2>$null | Out-Null
  $config.rootPid = 0
  Write-JsonFile $configPath $config
  [pscustomobject]@{ ok = $true; stopped = $true }
}

function Show-Status {
  $config = Read-Config
  Set-RuntimeEnvironment $config
  $manager = & ([string]$config.powershell) -NoLogo -NoProfile -NonInteractive -File (Join-Path $projectRoot 'scripts\session-manager.ps1') -Command status | ConvertFrom-Json
  $url = $null
  try { $url = Get-ServeUrl $config } catch {}
  [pscustomobject]@{
    ok = (Test-OwnedRoot $config) -and [bool]$manager.enabled
    rootRunning = (Test-OwnedRoot $config)
    managerRunning = [bool]$manager.enabled
    rootPid = if (Test-OwnedRoot $config) { [int]$config.rootPid } else { 0 }
    workdir = [string]$config.workdir
    url = $url
  }
}

switch ($Command) {
  'install' { Install-Host | ConvertTo-Json -Depth 8 }
  'start' { Start-Host | ConvertTo-Json -Depth 8 }
  'stop' { Stop-Host | ConvertTo-Json -Depth 8 }
  'status' { Show-Status | ConvertTo-Json -Depth 8 }
}
