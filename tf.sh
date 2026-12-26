#!/usr/bin/env bash
# Runs every command of this project through Docker, on Linux. Keep in sync with tf.ps1, its Windows counterpart.
# Usage: ./tf.sh <command> [args...] (./tf.sh help lists the commands)
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

# Turns off Docker's "What's next" ads.
export DOCKER_CLI_HINTS=false

# run_command <command> [args...]: runs a command in a new container.
# Hides Compose's "Container ... Created" lines; command output and errors still show.
run_command() { docker compose --progress quiet run --rm tools bash scripts/run-command.sh "$@"; }

# die <message>: reports the error and stops.
die() {
  echo "Error: $*" >&2
  exit 1
}

# Only what needs Docker itself is here; scripts/run-command.sh handles every other command inside the container.
case "$*" in
  '' | help | -h | --help) cat scripts/help-text.txt ;;
  build) docker compose build ;;
  'watcher start')
    # Checked here because the watcher itself could only write this to its log.
    [[ -d workload/.terraform ]] || die "The workload stack is not initialized. Run: workload init."
    [[ ! -e .succeeded ]] || die "The watcher has already succeeded. To run it again, delete .succeeded first."
    docker compose up -d watcher
    ;;
  'watcher stop') docker compose stop watcher ;;
  'watcher logs') docker compose logs -f --tail 100 watcher ;;
  'watcher status') docker compose ps watcher ;;
  'cleanup keys' | 'cleanup state' | 'cleanup config' | 'cleanup cache' | 'cleanup all')
    # Checked here because the container cannot see the watcher, which needs all of these files.
    [[ -z "$(docker compose ps -q --status running watcher)" ]] || die "The watcher is running. Run: watcher stop."
    run_command "$@"
    ;;
  *) run_command "$@" ;;
esac
