[CmdletBinding()]
param(
  [ValidateSet('start', 'stop', 'status')]
  [string]$Command = 'status',

  [int]$ApiPort = 7690
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$stateDirectory = Join-Path $env:LOCALAPPDATA 'remote-terminal-agent'
$statePath = Join-Path $stateDirectory 'session-manager.state.json'
$serverPath = Join-Path $PSScriptRoot 'session-manager-server.py'

function Write-JsonFile([string]$Path, [object]$Value) {
  $temporary = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
  [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
  Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Read-State {
  if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return $null }
  try {
    return Get-Content -LiteralPath $statePath -Raw -Encoding utf8 | ConvertFrom-Json
  } catch {
    throw "会话管理器状态文件无效：$statePath"
  }
}

function Resolve-Executable([string]$Name, [string]$Fallback) {
  $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($command) { return [IO.Path]::GetFullPath($command.Source) }
  if ($Fallback -and (Test-Path -LiteralPath $Fallback -PathType Leaf)) {
    return [IO.Path]::GetFullPath($Fallback)
  }
  throw "未找到 $Name"
}

function Get-PythonPath {
  return Resolve-Executable 'python.exe' ''
}

function Get-TailscalePath {
  return Resolve-Executable 'tailscale.exe' (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe')
}

function Get-ProcessRecord([int]$ProcessId) {
  if ($ProcessId -le 0) { return $null }
  return Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue
}

function Test-OwnedProcessId([int]$ProcessId) {
  $process = Get-ProcessRecord $ProcessId
  if (-not $process -or -not $process.CommandLine) { return $false }
  return [string]$process.Name -eq 'python.exe' -and
    [string]$process.CommandLine -like "*$serverPath*"
}

function Get-OwnedManagerProcesses {
  return @(Get-CimInstance Win32_Process -Filter "Name = 'python.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and [string]$_.CommandLine -like "*$serverPath*" })
}

function Test-OwnedManager([object]$State) {
  if (-not $State) { return $false }
  $pidProperty = $State.PSObject.Properties['pid']
  return $pidProperty -and (Test-OwnedProcessId ([int]$pidProperty.Value))
}

function Invoke-Health([int]$Port) {
  try {
    return Invoke-RestMethod "http://127.0.0.1:$Port/health" -TimeoutSec 2
  } catch {
    return $null
  }
}

function Set-ServeRoute([string]$Path, [string]$Target) {
  & (Get-TailscalePath) serve --bg --yes --set-path $Path $Target | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "无法配置 Tailscale Serve 路由：$Path" }
}

function Remove-ServeRoute([string]$Path) {
  $tailscale = Get-TailscalePath
  $status = & $tailscale serve status --json | ConvertFrom-Json
  $exists = @($status.Web.PSObject.Properties.Value.Handlers) |
    Where-Object { $_.PSObject.Properties.Name -contains $Path }
  if (-not $exists) { return }
  & $tailscale serve --bg --yes --set-path $Path off | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "无法移除 Tailscale Serve 路由：$Path" }
}

function Start-Manager {
  if (-not (Test-Path -LiteralPath $serverPath -PathType Leaf)) {
    throw "未找到会话管理服务：$serverPath"
  }
  [IO.Directory]::CreateDirectory($stateDirectory) | Out-Null
  $state = Read-State
  $health = Invoke-Health $ApiPort
  if ($health -and (Test-OwnedProcessId ([int]$health.pid))) {
    Set-ServeRoute '/api' "http://127.0.0.1:$ApiPort"
    Set-ServeRoute '/sessions' "http://127.0.0.1:$ApiPort/fallback"
    Write-Output "会话管理器已启用，PID=$($health.pid)，API=http://127.0.0.1:$ApiPort/api"
    return
  }
  foreach ($owned in @(Get-OwnedManagerProcesses)) {
    if (Get-Process -Id ([int]$owned.ProcessId) -ErrorAction SilentlyContinue) {
      & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID ([int]$owned.ProcessId) /T /F 2>$null | Out-Null
    }
  }
  Start-Sleep -Milliseconds 500

  $python = Get-PythonPath
  $startInfo = [Diagnostics.ProcessStartInfo]::new()
  $startInfo.FileName = $python
  $startInfo.WorkingDirectory = $PSScriptRoot
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  foreach ($argument in @($serverPath, '--port', [string]$ApiPort)) {
    [void]$startInfo.ArgumentList.Add($argument)
  }
  $process = [Diagnostics.Process]::Start($startInfo)
  if (-not $process) { throw '无法启动会话管理器。' }

  $health = $null
  $deadline = [DateTime]::UtcNow.AddSeconds(12)
  do {
    Start-Sleep -Milliseconds 150
    $health = Invoke-Health $ApiPort
  } while (-not $health -and [DateTime]::UtcNow -lt $deadline)
  if (-not $health -or -not $health.ok) {
    if (-not $process.HasExited) {
      & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $process.Id /T /F | Out-Null
    }
    throw '会话管理器启动超时。'
  }

  Set-ServeRoute '/api' "http://127.0.0.1:$ApiPort"
  Set-ServeRoute '/sessions' "http://127.0.0.1:$ApiPort/fallback"
  Write-Output "会话管理器已启用，PID=$($health.pid)，正式 API=/api"
}

function Stop-Manager {
  $state = Read-State
  $health = Invoke-Health $ApiPort
  if ($health -and (Test-OwnedProcessId ([int]$health.pid))) {
    $tokenProperty = if ($state) { $state.PSObject.Properties['shutdownToken'] } else { $null }
    try {
      if (-not $tokenProperty -or -not $tokenProperty.Value) { throw '状态文件缺少停止令牌。' }
      Invoke-RestMethod -Method Post "http://127.0.0.1:$ApiPort/shutdown" `
        -Headers @{ 'X-Session-Manager-Token' = [string]$tokenProperty.Value } -TimeoutSec 5 | Out-Null
    } catch {
      Write-Warning '优雅停止请求失败，将核对进程身份后终止。'
    }
  }
  $deadline = [DateTime]::UtcNow.AddSeconds(15)
  do {
    $owned = @(Get-OwnedManagerProcesses)
    if ($owned.Count -eq 0) { break }
    Start-Sleep -Milliseconds 200
  } while ([DateTime]::UtcNow -lt $deadline)
  foreach ($process in @(Get-OwnedManagerProcesses)) {
    if (Get-Process -Id ([int]$process.ProcessId) -ErrorAction SilentlyContinue) {
      & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID ([int]$process.ProcessId) /T /F 2>$null | Out-Null
    }
  }
  Remove-ServeRoute '/api'
  Remove-ServeRoute '/sessions'
  Write-JsonFile $statePath @{ version = 2; pid = 0; port = $ApiPort; stoppedAt = [DateTimeOffset]::Now.ToString('o') }
  Write-Output '会话管理器已停止。'
}

function Show-ManagerStatus {
  $health = Invoke-Health $ApiPort
  $enabled = $health -and (Test-OwnedProcessId ([int]$health.pid))
  $sessions = if ($enabled) {
    @((Invoke-RestMethod "http://127.0.0.1:$ApiPort/sessions" -TimeoutSec 5).sessions)
  } else {
    @()
  }
  [pscustomobject]@{
    enabled = [bool]$enabled
    pid = if ($enabled) { [int]$health.pid } else { 0 }
    api = if ($enabled) { "http://127.0.0.1:$ApiPort/api" } else { $null }
    sessions = @($sessions)
  } | ConvertTo-Json -Depth 8
}

switch ($Command) {
  'start' { Start-Manager }
  'stop' { Stop-Manager }
  'status' { Show-ManagerStatus }
}
