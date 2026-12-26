#!/usr/bin/env bash
# Downloads the backup of the platform stack's state from the state bucket. Never replaces a newer state, and keeps
# a copy of the state it replaces. Locks the state in the bucket meanwhile.
# Usage: restore-platform.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../platform" || exit 1

STATE="terraform.tfstate"
BUCKET="bucket-home-tfstate"
OBJECT="platform-state/terraform.tfstate"
export SUPPRESS_LABEL_WARNING=True

# die <message>: reports why nothing was restored and stops.
die() {
  echo "Error: $* Nothing was restored." >&2
  exit 1
}

# identity: prints "<lineage> <serial>" of the state file on stdin; fails if it is not one.
identity() { jq -er 'select(.lineage and .serial) | "\(.lineage) \(.serial)"' 2>/dev/null; }

source ../scripts/lock-state.sh
# In the same folder, so the final mv replaces the state in one step. Git ignores the name.
download=$(mktemp "$STATE.XXXXXX.backup") || die "Cannot write to platform/."
errors=$(mktemp)
trap 'rm -f "$download" "$errors"; unlock_state' EXIT
lock_state "platform state restore"
if ! oci --profile ADMIN os object get -bn "$BUCKET" --name "$OBJECT" --file - >"$download" 2>"$errors"; then
  # The CLI asks with HEAD, whose 404 has no error code. The lock proved that the bucket exists.
  ! grep -q '"status": 404' "$errors" || die "There is no backup in $BUCKET."
  cat "$errors" >&2
  die "Cannot read the backup in $BUCKET."
fi
read -r backup_lineage backup_serial < <(identity <"$download") || die "The backup in $BUCKET is not a valid state file."

if [[ -e "$STATE" ]]; then
  # A damaged local state is replaced too; its copy is kept below.
  if read -r lineage serial < <(identity <"$STATE"); then
    [[ "$lineage" == "$backup_lineage" ]] || die "The local state and the backup belong to different stacks. See platform/README.md."
    if ((serial > backup_serial)); then
      die "The local state (serial $serial) is newer than the backup (serial $backup_serial). Run: platform state backup."
    elif ((serial == backup_serial)); then
      cmp -s "$STATE" "$download" || die "The local state and the backup have the same serial ($serial) but different contents. See platform/README.md."
      echo "Already up to date (serial $serial)."
      exit 0
    fi
  fi
  kept="$STATE.$(date -u '+%Y%m%d-%H%M%S').backup"
  cp -p "$STATE" "$kept" || die "Cannot keep a copy of the local state."
  echo "Kept the previous local state as platform/$kept."
fi

# mktemp creates private files; Terraform's own state files are readable by the project's owner.
chmod 644 "$download" && mv -f "$download" "$STATE" || die "Cannot write platform/$STATE."
echo "Restored serial $backup_serial from $BUCKET/$OBJECT."
echo "Next: run platform init, then platform plan. It must report no changes."
