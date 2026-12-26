# Runs every command of this project through Docker, on Windows. Keep in sync with tf.sh, its Linux counterpart.
# Usage: .\tf.ps1 <command> [args...] (.\tf.ps1 help lists the commands)

# No param block: PowerShell would take arguments such as -c as abbreviated parameter names.
$ErrorActionPreference = 'Stop'
$ComposeFile = Join-Path $PSScriptRoot 'compose.yml'

# Invoke-Compose <args>: runs docker compose and stops if it fails.
function Invoke-Compose {
  param([string[]]$ComposeArgs)
  # PowerShell before 7.3 drops double quotes inside arguments, e.g. this["arm-1"], unless they are escaped.
  if ($PSNativeCommandArgumentPassing -in $null, 'Legacy') {
    $ComposeArgs = $ComposeArgs -replace '(\\*)"', '$1$1\"'
  }
  # Turns off Docker's "What's next" ads; restored so the caller's session keeps its own setting.
  $Hints = $env:DOCKER_CLI_HINTS
  try {
    $env:DOCKER_CLI_HINTS = 'false'
    & docker compose -f $ComposeFile @ComposeArgs
  }
  finally {
    $env:DOCKER_CLI_HINTS = $Hints
  }
  if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
  }
}

# Invoke-RunCommand <args>: runs a command in a new container.
# Hides Compose's "Container ... Created" lines; command output and errors still show.
function Invoke-RunCommand {
  param([string[]]$CommandArgs)
  Invoke-Compose (@('--progress', 'quiet', 'run', '--rm', 'tools', 'bash', 'scripts/run-command.sh') + $CommandArgs)
}

# Stop-WithError <message>: reports the error and stops.
function Stop-WithError {
  param([string]$Message)
  [Console]::Error.WriteLine("Error: $Message")
  exit 1
}

# Only what needs Docker itself is here; scripts/run-command.sh handles every other command inside the container.
switch -CaseSensitive ("$args") {
  { $_ -cin '', 'help', '-h', '--help' } { Get-Content (Join-Path $PSScriptRoot 'scripts/help-text.txt') }
  'build' { Invoke-Compose @('build') }
  'watcher start' {
    # Checked here because the watcher itself could only write this to its log.
    if (-not (Test-Path (Join-Path $PSScriptRoot 'workload/.terraform'))) {
      Stop-WithError 'The workload stack is not initialized. Run: workload init.'
    }
    if (Test-Path (Join-Path $PSScriptRoot '.succeeded')) {
      Stop-WithError 'The watcher has already succeeded. To run it again, delete .succeeded first.'
    }
    Invoke-Compose @('up', '-d', 'watcher')
  }
  'watcher stop' { Invoke-Compose @('stop', 'watcher') }
  'watcher logs' { Invoke-Compose @('logs', '-f', '--tail', '100', 'watcher') }
  'watcher status' { Invoke-Compose @('ps', 'watcher') }
  { $_ -cin 'cleanup keys', 'cleanup state', 'cleanup config', 'cleanup cache', 'cleanup all' } {
    # Checked here because the container cannot see the watcher, which needs all of these files.
    if (Invoke-Compose @('ps', '-q', '--status', 'running', 'watcher')) {
      Stop-WithError 'The watcher is running. Run: watcher stop.'
    }
    Invoke-RunCommand $args
  }
  default { Invoke-RunCommand $args }
}
