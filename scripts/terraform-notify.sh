#!/usr/bin/env bash
# Runs terraform apply or destroy on a stack, then tells Telegram what changed. Keeps Terraform's exit code.
# Usage: terraform-notify.sh <workload|platform> <apply|destroy> [args...]
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stack="$1"
shift
cd "$SCRIPTS/../$stack" || exit 1

log=$(mktemp)
before=$(mktemp)
trap 'rm -f "$log" "$before"' EXIT

# Without Telegram settings there is no message to prepare, so skip reading the state.
notify=false
if [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]]; then
  notify=true
  terraform state pull >"$before" 2>/dev/null
fi

started=$(date +%s)
# script(1) records the output while Terraform still sees a terminal, so colors and the "yes" prompt keep working.
if [[ -t 0 && -t 1 ]]; then
  SHELL=/bin/bash script -qec "$(printf '%q ' terraform "$@")" "$log"
else
  terraform "$@" 2>&1 | tee "$log"
fi
rc=$?

if $notify; then
  result=succeeded
  ((rc == 0)) || result=failed
  STARTED=$started bash "$SCRIPTS/notify-changes.sh" "$log" "$before" "OCI $stack: $1 $result" || true
fi
exit "$rc"
