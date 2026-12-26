#!/usr/bin/env bash
# Uploads the platform stack's local state to the state bucket. Refuses if the backup is newer or from another stack.
# Locks the state in the bucket meanwhile.
# Usage: backup-platform.sh [--check]
# --check only compares the two, without a lock:
# exit 0 = in sync, 1 = do not apply, 2 = needs attention.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../platform" || exit 1

STATE="terraform.tfstate"
BUCKET="bucket-home-tfstate"
OBJECT="platform-state/terraform.tfstate"
export SUPPRESS_LABEL_WARNING=True

check=false
[[ "${1:-}" != --check ]] || check=true

# die <message>: reports why nothing was uploaded and stops.
die() {
  if $check; then printf '%s\n' "$*"; else echo "Error: $* Nothing was uploaded." >&2; fi
  exit 1
}

# note <message>: with --check, reports something to look at and stops before the upload.
note() {
  if $check; then printf '%s\n' "$*"; exit 2; fi
}

# identity: prints "<lineage> <serial>" of the state file on stdin; fails if it is not one.
identity() { jq -er 'select(.lineage and .serial) | "\(.lineage) \(.serial)"' 2>/dev/null; }

lineage=""
if [[ -f "$STATE" ]]; then
  read -r lineage serial < <(identity <"$STATE") || die "platform/$STATE is not a valid state file."
elif ! $check; then
  die "platform/$STATE does not exist."
fi

source ../scripts/lock-state.sh
errors=$(mktemp)
trap 'rm -f "$errors"; unlock_state' EXIT
# Before reading the backup, so it cannot change between the comparison and the upload.
$check || lock_state "platform state backup"
if backup=$(oci --profile ADMIN os object get -bn "$BUCKET" --name "$OBJECT" --file - 2>"$errors"); then
  [[ -n "$lineage" ]] || die "platform/$STATE is missing but a backup exists. Restore it first, see platform/README.md."
  read -r backup_lineage backup_serial < <(identity <<<"$backup") || die "The backup in $BUCKET is not a valid state file."
  [[ "$backup_lineage" == "$lineage" ]] || die "The backup in $BUCKET belongs to a different stack."
  if ((backup_serial > serial)); then
    die "The local state (serial $serial) is older than the backup (serial $backup_serial). See platform/README.md."
  elif ((backup_serial == serial)); then
    # Two machines applying from the same state reach the same serial with different contents.
    [[ "$backup" == "$(<"$STATE")" ]] || die "The local state and the backup have the same serial ($serial) but different contents. See platform/README.md."
    message="Already up to date (serial $serial)."
    if $check; then printf '%s\n' "$message"; else echo "$message"; fi
    exit 0
  fi
  note "The local state (serial $serial) is newer than the backup (serial $backup_serial). Run: platform state backup"
elif grep -q '"status": 404' "$errors"; then
  # OCI also answers 404 without permission, so make sure that there really is no backup.
  if objects=$(oci --profile ADMIN os object list -bn "$BUCKET" --prefix "$OBJECT" 2>"$errors"); then
    ! jq -e --arg name "$OBJECT" 'any(.data[]?; .name == $name)' <<<"$objects" >/dev/null 2>&1 ||
      die "The backup in $BUCKET exists but cannot be read."
  # Before the first apply there is no bucket; once it is in the state it must be there.
  elif ! grep -q 'BucketNotFound' "$errors" ||
    jq -e 'any(.resources[]?; .type == "oci_objectstorage_bucket")' "$STATE" >/dev/null 2>&1; then
    cat "$errors" >&2
    die "Cannot read the backup in $BUCKET."
  fi
  [[ -n "$lineage" ]] || note "No local state and no backup found. Continue only if this is the first run."
  note "No backup found for the local state (serial $serial). Run after apply: platform state backup"
else
  cat "$errors" >&2
  die "Cannot read the backup in $BUCKET."
fi

oci --profile ADMIN os object put -bn "$BUCKET" --name "$OBJECT" --file "$STATE" --force >/dev/null || die "Upload failed."
echo "Uploaded serial $serial to $BUCKET/$OBJECT."
