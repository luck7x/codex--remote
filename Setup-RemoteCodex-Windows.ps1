[CmdletBinding()]
param(
  [string]$WorkingDirectory
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Refresh-Path {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $env:PATH = @($machine, $user) -join ';'
}

function Require-Winget {
  $command = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $command) {
    throw '未找到 winget。请先从 Microsoft Store 安装“应用安装程序”，然后重新运行。'
  }
  return $command.Source
}

function Install-WingetPackage([string]$Id, [string]$Label) {
  Write-Host "==> 安装 $Label" -ForegroundColor Cyan
  & (Require-Winget) install --id $Id --exact --source winget --accept-source-agreements --accept-package-agreements | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "$Label 安装失败。" }
  Refresh-Path
}

function Find-File([string[]]$Candidates) {
  foreach ($candidate in $Candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
      return [IO.Path]::GetFullPath($candidate)
    }
  }
  return $null
}

function Find-Application([string]$Name, [string[]]$Fallbacks) {
  $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($command) { return [IO.Path]::GetFullPath($command.Source) }
  return Find-File $Fallbacks
}

function Find-PowerShell7 {
  return Find-Application 'pwsh.exe' @(
    (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')
  )
}

function Ensure-PowerShell7 {
  $path = Find-PowerShell7
  if (-not $path) {
    Install-WingetPackage 'Microsoft.PowerShell' 'PowerShell 7'
    $path = Find-PowerShell7
  }
  if (-not $path) { throw '安装后仍未找到 PowerShell 7。' }
  return $path
}

if ($PSVersionTable.PSEdition -ne 'Core') {
  $pwsh = Ensure-PowerShell7
  $arguments = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
  if ($WorkingDirectory) { $arguments += @('-WorkingDirectory', $WorkingDirectory) }
  & $pwsh @arguments
  exit $LASTEXITCODE
}

function Find-Python {
  $path = Find-Application 'python.exe' @()
  if ($path -and $path -notlike '*\WindowsApps\python.exe') { return $path }
  $matches = @(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\Python') -Filter python.exe -File -Recurse -ErrorAction SilentlyContinue |
    Sort-Object FullName -Descending)
  if ($matches.Count -gt 0) { return $matches[0].FullName }
  return $null
}

function Find-Ttyd {
  $path = Find-Application 'ttyd.exe' @()
  if ($path) { return $path }
  $packageRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
  $match = Get-ChildItem -LiteralPath $packageRoot -Filter ttyd.exe -File -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1
  if ($match) { return $match.FullName }
  return $null
}

function Find-Tailscale {
  return Find-Application 'tailscale.exe' @(
    (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe')
  )
}

function Find-Codex {
  foreach ($name in @('codex.exe', 'codex.cmd', 'codex.ps1')) {
    $command = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
      return [IO.Path]::GetFullPath($command.Source)
    }
  }
  return Find-File @(
    (Join-Path $HOME '.local\bin\codex.exe'),
    (Join-Path $HOME '.codex\bin\codex.exe'),
    (Join-Path $env:APPDATA 'npm\codex.cmd'),
    (Join-Path $env:APPDATA 'npm\codex.ps1')
  )
}

function Ensure-Dependency([string]$Resolver, [string]$PackageId, [string]$Label) {
  $path = & $Resolver
  if (-not $path) {
    Install-WingetPackage $PackageId $Label
    $path = & $Resolver
  }
  if (-not $path) { throw "安装后仍未找到 $Label。" }
  return [IO.Path]::GetFullPath($path)
}

function Ensure-Codex {
  $path = Find-Codex
  if (-not $path) {
    Write-Host '==> 安装 OpenAI Codex CLI' -ForegroundColor Cyan
    $installer = Invoke-RestMethod 'https://chatgpt.com/codex/install.ps1'
    & ([scriptblock]::Create([string]$installer)) | Out-Host
    Refresh-Path
    $path = Find-Codex
  }
  if (-not $path) { throw 'Codex 安装完成后仍未找到可执行文件。' }
  & $path --version | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'Codex 无法运行。' }
  & $path login status 2>$null | Out-Null
  if ($LASTEXITCODE -ne 0) {
    Write-Host '==> 登录 Codex（只使用 OpenAI 官方流程）' -ForegroundColor Cyan
    & $path login | Out-Host
  }
  & $path login status | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'Codex 尚未登录。' }
  return [IO.Path]::GetFullPath($path)
}

function Wait-TailscaleLogin([string]$Tailscale) {
  $status = $null
  try { $status = (& $Tailscale status --json 2>$null) | ConvertFrom-Json } catch {}
  if (-not $status -or [string]$status.BackendState -ne 'Running') {
    Write-Host '==> 登录客户自己的 Tailscale 账号' -ForegroundColor Cyan
    Write-Host '账号和密码只输入 Tailscale 官方客户端或浏览器，本程序不会读取。'
    & $Tailscale up
    $deadline = [datetime]::UtcNow.AddMinutes(10)
    do {
      Start-Sleep -Seconds 2
      try { $status = (& $Tailscale status --json 2>$null) | ConvertFrom-Json } catch { $status = $null }
    } while ((-not $status -or [string]$status.BackendState -ne 'Running') -and [datetime]::UtcNow -lt $deadline)
  }
  if (-not $status -or [string]$status.BackendState -ne 'Running') {
    throw '等待 Tailscale 登录超时。'
  }
  $userId = [string]$status.Self.UserID
  $account = $null
  $userProperty = $status.User.PSObject.Properties[$userId]
  if ($userProperty) { $account = $userProperty.Value.LoginName }
  if ($account) { Write-Host "Tailscale 账号：$account" -ForegroundColor Green }
}

Require-Winget | Out-Null
$pwsh = Ensure-PowerShell7
$python = Ensure-Dependency 'Find-Python' 'Python.Python.3.12' 'Python 3.12'
$ttyd = Ensure-Dependency 'Find-Ttyd' 'tsl0922.ttyd' 'ttyd'
$tailscale = Ensure-Dependency 'Find-Tailscale' 'Tailscale.Tailscale' 'Tailscale'
Wait-TailscaleLogin $tailscale
$codex = Ensure-Codex

if (-not $WorkingDirectory) {
  $answer = Read-Host "请输入 Codex 默认工作目录（直接回车使用 $HOME）"
  $WorkingDirectory = if ($answer) { $answer } else { $HOME }
}
$resolvedWorkdir = (Resolve-Path -LiteralPath $WorkingDirectory -ErrorAction Stop).ProviderPath
if (-not (Test-Path -LiteralPath $resolvedWorkdir -PathType Container)) {
  throw "工作目录不存在：$resolvedWorkdir"
}

Write-Host '==> 安装并启动 Remote Codex Host' -ForegroundColor Cyan
& $pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'scripts\windows-host.ps1') `
  -Command install `
  -WorkingDirectory $resolvedWorkdir `
  -TtydPath $ttyd `
  -PowerShellPath $pwsh `
  -TailscalePath $tailscale `
  -PythonPath $python `
  -CodexPath $codex
if ($LASTEXITCODE -ne 0) { throw 'Remote Codex Host 启动失败。' }

Write-Host '安装完成。手机需登录同一 Tailnet，然后打开上方输出的 HTTPS 地址。' -ForegroundColor Green
