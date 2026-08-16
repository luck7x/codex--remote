[CmdletBinding()]
param(
  [Parameter(Mandatory)]
  [string]$OutputPath,

  [string]$TtydPath,

  [string]$ShellPath,

  [string]$WorkingDirectory = (Get-Location).ProviderPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-FreeTcpPort {
  $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
  try {
    $listener.Start()
    return ([Net.IPEndPoint]$listener.LocalEndpoint).Port
  } finally {
    $listener.Stop()
  }
}

function Resolve-ExecutablePath([string]$Path, [string]$CommandName, [string]$Label) {
  $resolved = $null
  if ($Path) {
    $resolved = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath
  } else {
    $command = Get-Command $CommandName -CommandType Application -ErrorAction SilentlyContinue |
      Select-Object -First 1
    if ($command) {
      $resolved = $command.Source
    } elseif ($CommandName -eq 'ttyd.exe') {
      $packageRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
      $match = Get-ChildItem -LiteralPath $packageRoot -Filter 'ttyd.exe' -File -Recurse -ErrorAction SilentlyContinue |
        Select-Object -First 1
      if ($match) { $resolved = $match.FullName }
    }
  }

  if (-not $resolved -or -not [IO.Path]::IsPathFullyQualified($resolved) -or -not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
    throw "$Label must be an existing absolute executable path."
  }
  return [IO.Path]::GetFullPath($resolved)
}

$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$stylePath = Join-Path $projectRoot 'web\mobile-terminal\composer.css'
$scriptPath = Join-Path $projectRoot 'web\mobile-terminal\composer.js'
$sessionStylePath = Join-Path $projectRoot 'web\mobile-terminal\session-sidebar.css'
$sessionScriptPath = Join-Path $projectRoot 'web\mobile-terminal\session-sidebar.js'
foreach ($assetPath in @($stylePath, $scriptPath, $sessionStylePath, $sessionScriptPath)) {
  if (-not (Test-Path -LiteralPath $assetPath -PathType Leaf)) {
    throw "Required mobile asset was not found: $assetPath"
  }
}

$ttydExecutable = Resolve-ExecutablePath $TtydPath 'ttyd.exe' 'ttyd'
$shellExecutable = Resolve-ExecutablePath $ShellPath 'pwsh.exe' 'shell'
$absoluteWorkingDirectory = (Resolve-Path -LiteralPath $WorkingDirectory -ErrorAction Stop).ProviderPath
if (-not [IO.Path]::IsPathFullyQualified($absoluteWorkingDirectory) -or -not (Test-Path -LiteralPath $absoluteWorkingDirectory -PathType Container)) {
  throw 'WorkingDirectory must be an existing absolute directory.'
}
$absoluteWorkingDirectory = [IO.Path]::GetFullPath($absoluteWorkingDirectory)

$absoluteOutputPath = [IO.Path]::GetFullPath($OutputPath)
$outputDirectory = Split-Path -Parent $absoluteOutputPath
if (-not $outputDirectory) { throw 'OutputPath must include a file name.' }
[IO.Directory]::CreateDirectory($outputDirectory) | Out-Null

$runId = [Guid]::NewGuid().ToString('N')
$stdoutLog = Join-Path $env:TEMP "ttyd-mobile-index-$runId.out.log"
$stderrLog = Join-Path $env:TEMP "ttyd-mobile-index-$runId.err.log"
$port = Get-FreeTcpPort
$process = $null
$stdoutTask = $null
$stderrTask = $null
$failure = $null
$cleanupProblems = [Collections.Generic.List[string]]::new()

try {
  $startInfo = [Diagnostics.ProcessStartInfo]::new()
  $startInfo.FileName = $ttydExecutable
  $startInfo.WorkingDirectory = $absoluteWorkingDirectory
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true
  foreach ($argument in @(
    '-i', '127.0.0.1',
    '-p', [string]$port,
    '-w', $absoluteWorkingDirectory,
    $shellExecutable, '-NoLogo', '-NoProfile'
  )) {
    [void]$startInfo.ArgumentList.Add($argument)
  }

  $process = [Diagnostics.Process]::new()
  $process.StartInfo = $startInfo
  if (-not $process.Start()) { throw 'Failed to start temporary ttyd.' }
  $stdoutTask = $process.StandardOutput.ReadToEndAsync()
  $stderrTask = $process.StandardError.ReadToEndAsync()

  $response = $null
  $deadline = [DateTime]::UtcNow.AddSeconds(15)
  do {
    if ($process.HasExited) {
      throw "Temporary ttyd exited before serving HTML (exit code $($process.ExitCode))."
    }
    Start-Sleep -Milliseconds 100
    try {
      $response = Invoke-WebRequest "http://127.0.0.1:$port/" -UseBasicParsing -TimeoutSec 2
    } catch {
      $response = $null
    }
  } while (-not $response -and [DateTime]::UtcNow -lt $deadline)

  if (-not $response -or [int]$response.StatusCode -ne 200) {
    throw 'Timed out waiting for the temporary localhost ttyd page.'
  }

  $listeners = @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)
  if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1' -or $listeners[0].OwningProcess -ne $process.Id) {
    $actual = ($listeners | ForEach-Object { "$($_.LocalAddress)/PID=$($_.OwningProcess)" }) -join ', '
    throw "Temporary ttyd listener was not exclusively 127.0.0.1 and owned by PID $($process.Id): $actual"
  }

  $nativeHtml = [string]$response.Content
  if ($nativeHtml.Length -lt 100000 -or $nativeHtml -notmatch '<script' -or $nativeHtml -notmatch '</body>') {
    throw 'Fetched response does not look like the native ttyd single-file HTML bundle.'
  }

  $css = Get-Content -LiteralPath $stylePath -Raw -Encoding utf8
  $javascript = Get-Content -LiteralPath $scriptPath -Raw -Encoding utf8
  $sessionCss = Get-Content -LiteralPath $sessionStylePath -Raw -Encoding utf8
  $sessionJavascript = Get-Content -LiteralPath $sessionScriptPath -Raw -Encoding utf8
  if (
    $css -notmatch 'ttyd-mobile-composer:style' -or
    $javascript -notmatch 'ttyd-mobile-composer:script' -or
    $sessionCss -notmatch 'ttyd-mobile-session-sidebar:style' -or
    $sessionJavascript -notmatch 'ttyd-mobile-session-sidebar:script'
  ) {
    throw 'Mobile terminal assets are missing their injection markers.'
  }

  $viewportTag = '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
  $viewportPattern = '<meta[^>]+name=["'']viewport["''][^>]*>'
  if ([regex]::IsMatch($nativeHtml, $viewportPattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
    $nativeHtml = [regex]::Replace(
      $nativeHtml,
      $viewportPattern,
      $viewportTag,
      [Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
  } else {
    $nativeHtml = $nativeHtml.Replace('<head>', "<head>`n$viewportTag")
  }

  $styleBlock = "`n<style id=`"ttyd-mobile-composer-style`">`n$css`n</style>`n"
  $sessionStyleBlock = "`n<style id=`"ttyd-mobile-session-sidebar-style`">`n$sessionCss`n</style>`n"
  $scriptBlock = "`n<script id=`"ttyd-mobile-composer-script`">`n$javascript`n</script>`n"
  $sessionScriptBlock = "`n<script id=`"ttyd-mobile-session-sidebar-script`">`n$sessionJavascript`n</script>`n"
  $enhancedHtml = $nativeHtml.Replace('</head>', "$styleBlock$sessionStyleBlock</head>")
  $enhancedHtml = $enhancedHtml.Replace('</body>', "$scriptBlock$sessionScriptBlock</body>")
  $viewportCount = [regex]::Matches(
    $enhancedHtml,
    $viewportPattern,
    [Text.RegularExpressions.RegexOptions]::IgnoreCase
  ).Count
  if (
    $enhancedHtml -eq $nativeHtml -or
    $enhancedHtml -notmatch 'id="ttyd-mobile-composer-style"' -or
    $enhancedHtml -notmatch 'id="ttyd-mobile-composer-script"' -or
    $enhancedHtml -notmatch 'id="ttyd-mobile-session-sidebar-style"' -or
    $enhancedHtml -notmatch 'id="ttyd-mobile-session-sidebar-script"' -or
    $viewportCount -ne 1 -or
    $enhancedHtml -notmatch 'width=device-width, initial-scale=1, viewport-fit=cover'
  ) {
    throw 'Failed to inject the mobile viewport and assets into the native ttyd HTML.'
  }

  [IO.File]::WriteAllText($absoluteOutputPath, $enhancedHtml, [Text.UTF8Encoding]::new($false))
  Write-Output "Generated $absoluteOutputPath from native ttyd HTML on temporary 127.0.0.1:$port."
} catch {
  $failure = $_
} finally {
  if ($process) {
    try {
      $process.Refresh()
      if (-not $process.HasExited) {
        Stop-Process -Id $process.Id -Force -ErrorAction Stop
      }
      if (-not $process.WaitForExit(5000)) {
        $cleanupProblems.Add("Temporary ttyd PID $($process.Id) did not exit within 5 seconds.")
      }
      if ($stdoutTask) { [IO.File]::WriteAllText($stdoutLog, $stdoutTask.GetAwaiter().GetResult()) }
      if ($stderrTask) { [IO.File]::WriteAllText($stderrLog, $stderrTask.GetAwaiter().GetResult()) }
    } catch {
      $cleanupProblems.Add("Unable to stop temporary ttyd PID $($process.Id): $($_.Exception.Message)")
    } finally {
      $process.Dispose()
    }
  }

  try {
    $releaseDeadline = [DateTime]::UtcNow.AddSeconds(5)
    do {
      $remaining = @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)
      if ($remaining.Count -eq 0) { break }
      Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $releaseDeadline)
    if ($remaining.Count -ne 0) {
      $cleanupProblems.Add("Temporary port $port remained in LISTEN state.")
    }
  } catch {
    $cleanupProblems.Add("Unable to verify temporary port release: $($_.Exception.Message)")
  }

  Remove-Item -LiteralPath $stdoutLog, $stderrLog -Force -ErrorAction SilentlyContinue
  $leftoverLogs = @(@($stdoutLog, $stderrLog) | Where-Object { Test-Path -LiteralPath $_ })
  if ($leftoverLogs.Count -gt 0) {
    $cleanupProblems.Add("Temporary logs were not removed: $($leftoverLogs -join ', ')")
  }
}

if ($failure) {
  $message = $failure.Exception.Message
  if ($cleanupProblems.Count -gt 0) { $message += " Cleanup: $($cleanupProblems -join ' ')" }
  throw $message
}
if ($cleanupProblems.Count -gt 0) {
  throw "Generation cleanup failed: $($cleanupProblems -join ' ')"
}

Write-Output "Cleanup verified: temporary ttyd stopped, port $port released, and logs removed."
