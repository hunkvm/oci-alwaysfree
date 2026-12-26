#!/usr/bin/env bash
# Runs the commands of tf.sh and tf.ps1 inside the container, except those that control Docker itself.
# Usage: run-command.sh <command> [args...] (help-text.txt lists the commands)
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
trap 'bash scripts/fix-owner.sh' EXIT

typed="$*"
# unknown <suggestion...>: reports an unknown command, suggests others, and stops.
unknown() {
  printf "Error: Unknown command '%s'. Use:\n" "$typed" >&2
  printf '  %s\n' "$@" >&2
  exit 1
}

# Shows the help of the project for its own commands, and for a stack without a command. Terraform and the OCI CLI have
# their own, e.g. platform plan --help.
own='(build|shell|keygen|telegram|watcher|cleanup|platform state (backup|restore|versions|purge))( .+)?'
own+='|(platform|workload)( preflight| setup-user)?'
if [[ "$typed" == platform || "$typed" == workload || "$typed" =~ ^($own)\ (help|-h|--help)$ ]]; then
  cat scripts/help-text.txt
  exit
fi

# Commands without further arguments; anything extra falls through to the suggestions below.
case "$typed" in
  'keygen ssh' | 'keygen admin' | 'keygen default') bash scripts/keygen.sh "$2"; exit ;;
  'telegram test') bash scripts/notify-telegram.sh $'<b>OCI Always Free</b>\nTelegram notifications work.' && echo "Test message sent."; exit ;;
  shell) bash; exit ;;
  'cleanup keys' | 'cleanup state' | 'cleanup config' | 'cleanup cache' | 'cleanup all' | \
    'cleanup keys --dry-run' | 'cleanup state --dry-run' | 'cleanup config --dry-run' | \
    'cleanup cache --dry-run' | 'cleanup all --dry-run')
    bash scripts/cleanup.sh "$2" "${3:-}"
    exit
    ;;
  'workload preflight' | 'platform preflight') bash scripts/preflight.sh "$1"; exit ;;
  'platform setup-user') bash scripts/setup-user.sh; exit ;;
  # Not Terraform commands, unlike the rest of "state".
  'platform state backup') bash scripts/backup-platform.sh; exit ;;
  'platform state restore') bash scripts/restore-platform.sh; exit ;;
  'platform state versions' | 'platform state versions --all') bash scripts/list-versions.sh "${4:-}"; exit ;;
  'platform state purge platform' | 'platform state purge workload' | 'platform state purge all' | \
    'platform state purge platform --dry-run' | 'platform state purge workload --dry-run' | \
    'platform state purge all --dry-run')
    bash scripts/purge-states.sh "$4" "${5:-}"
    exit
    ;;
esac

# Close misses of the state and cleanup commands. Without this, Terraform would get those that start with a stack.
short="${typed#platform }"
short="${short#workload }"
case "$short " in
  'backup '* | 'state backup '*) unknown 'platform state backup' ;;
  'restore '* | 'state restore '*) unknown 'platform state restore' ;;
  # A plain "version" is a Terraform command.
  'versions '* | 'state versions '* | 'state version '*)
    unknown 'platform state versions' 'platform state versions --all'
    ;;
  'purge '* | 'state purge '*)
    unknown 'platform state purge platform [--dry-run]' 'platform state purge workload [--dry-run]' \
      'platform state purge all [--dry-run]'
    ;;
  'cleanup '* | 'clean '*)
    unknown 'cleanup keys [--dry-run]' 'cleanup state [--dry-run]' 'cleanup config [--dry-run]' \
      'cleanup cache [--dry-run]' 'cleanup all [--dry-run]'
    ;;
esac

group="${1:-}"
action="${2:-}"
case "$group" in
  oci) "$@" ;;
  workload | platform)
    case "$action" in
      preflight) unknown "$group preflight" ;;
      start | stop | logs | status) unknown "watcher $action" ;;
      setup-user) unknown 'platform setup-user' ;;
      apply | destroy) bash scripts/terraform-notify.sh "$@" ;;
      *) shift; terraform -chdir="$group" "$@" ;;
    esac
    ;;
  keygen) unknown 'keygen ssh' 'keygen admin' 'keygen default' ;;
  telegram) unknown 'telegram test' ;;
  build | shell) unknown "$group" ;;
  watcher) unknown 'watcher start' 'watcher stop' 'watcher logs' 'watcher status' ;;
  start | stop | logs | status) unknown "watcher $group" ;;
  setup-user) unknown 'platform setup-user' ;;
  preflight | init | validate | plan | apply | destroy | output | test | fmt | state | import | show)
    unknown "workload $group" "platform $group"
    ;;
  *) unknown help ;;
esac
