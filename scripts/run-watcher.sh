#!/usr/bin/env bash
# Runs terraform apply on the workload stack until it succeeds, and tells Telegram the result. Never deletes a VM.
# Usage: run-watcher.sh (as the watcher service in the container)
# Retries only when OCI is out of capacity, the request is rate limited, the network fails, or the plan is stale.
set -uo pipefail

# One stream keeps the lines in order in the container's log.
exec 2>&1

SENTINEL="/workspace/.succeeded"
INTERVAL="${RETRY_INTERVAL_SECONDS:-300}"
LOG_TMP="/tmp/tf-apply.log"
PLAN_TMP="/tmp/tf-apply.plan"
STATE_TMP="/tmp/tf-before.tfstate"

# now [offset]: prints the current time, or the time after an offset such as "+300 seconds".
now() { date -u -d "${1:-now}" '+%Y-%m-%d %H:%M:%S UTC'; }

stop_handler() {
  echo "Received stop signal. Watcher stopped at $(now)."
  exit 0
}
trap stop_handler TERM INT
trap 'bash /workspace/scripts/fix-owner.sh' EXIT

# apply_without_deleting_vms: applies exactly the plan it checked. Refuses one that deletes or recreates a VM,
# because that wipes its disk. -lock-timeout waits while a manual plan or apply holds the state lock.
apply_without_deleting_vms() {
  local doomed
  terraform plan -input=false -no-color -lock-timeout=5m -out="${PLAN_TMP}" || return 1
  doomed=$(terraform show -json "${PLAN_TMP}" | jq -er '[.resource_changes[]? | select(.type == "oci_core_instance" and any(.change.actions[]; . == "delete")) | .address] | join(", ")') || return 1
  if [[ -n "${doomed}" ]]; then
    echo "BLOCKED: this apply would delete or recreate ${doomed}"
    return 1
  fi
  terraform apply -input=false -no-color -lock-timeout=5m "${PLAN_TMP}"
}

# notify <title> [always]: reports what the last attempt changed. Lines after the first explain the title.
# "always" sends the message even if nothing changed.
notify() {
  ATTEMPTS="${attempt}" STARTED="${started}" bash /workspace/scripts/notify-changes.sh "${LOG_TMP}" "${STATE_TMP}" "$@"
}

if [[ -f "${SENTINEL}" ]]; then
  echo "Already succeeded ($(cat "${SENTINEL}")). Remove .succeeded to run again."
  exit 0
fi

if ! [[ "${INTERVAL}" =~ ^[0-9]+$ ]] || (( INTERVAL < 10 )); then
  echo "Error: RETRY_INTERVAL_SECONDS must be an integer >= 10 (got: '${INTERVAL}'). Watcher stopped."
  exit 1
fi

if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
  echo "Telegram is not set up in .env: running without notifications."
fi

cd /workspace/workload || exit 1

echo "Running preflight checks..."
if ! bash /workspace/scripts/preflight.sh workload; then
  echo "Error: Preflight failed. Watcher stopped at $(now)."
  exit 1
fi

attempt=0
started=$(date +%s)
while true; do
  attempt=$((attempt + 1))
  echo "Attempt #${attempt} started at $(now): running terraform apply..."
  terraform state pull >"${STATE_TMP}" 2>/dev/null

  if apply_without_deleting_vms 2>&1 | tee "${LOG_TMP}"; then
    echo "Attempt #${attempt}: apply succeeded at $(now)."

    INSTANCE_ID=$(terraform output -raw instance_id 2>/dev/null || echo "N/A")
    notify "OCI watcher: apply succeeded"
    if [[ $? == 3 ]]; then
      echo "Nothing to change."
      notify $'OCI watcher stopped: nothing to change\nEverything already matches the configuration.' always
    fi

    printf '%s attempt=%s instance_id=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "${attempt}" "${INSTANCE_ID}" > "${SENTINEL}"
    echo "Saved ${SENTINEL}. Watcher finished."
    exit 0
  fi

  if blocked=$(grep '^BLOCKED: ' "${LOG_TMP}"); then
    echo "Error: Nothing was changed. Watcher stopped at $(now)."
    notify "OCI watcher stopped: nothing was changed"$'\n'"This${blocked#BLOCKED: this}, wiping its disk. Fix workload/terraform.tfvars, or run workload apply yourself if you want this." always
    exit 1
  elif grep -qiE 'Out of host capacity|Out of capacity' "${LOG_TMP}"; then
    echo "Attempt #${attempt}: out of host capacity."
  elif grep -qiE 'TooManyRequests|dial tcp' "${LOG_TMP}"; then
    echo "Attempt #${attempt}: rate limit or network error."
  elif grep -q 'Saved plan is stale' "${LOG_TMP}"; then
    echo "Attempt #${attempt}: the state changed after planning."
  else
    echo "Error: Apply failed for a reason retrying will not fix. Watcher stopped at $(now)."
    notify $'OCI watcher stopped: apply failed\nRun watcher logs for details, and check the OCI Console for VMs before restarting.' always
    exit 1
  fi

  # A failed apply can still have changed something, such as creating the NAT gateway before a VM hit the capacity
  # limit.
  notify "OCI watcher: apply failed after changing some resources"$'\n'"Trying again in ${INTERVAL}s."

  echo "Next attempt at $(now "+${INTERVAL} seconds")."
  sleep "${INTERVAL}" &
  wait $! || true
done
