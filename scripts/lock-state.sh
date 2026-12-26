#!/usr/bin/env bash
# Locks the platform state in the bucket the way Terraform's OCI backend does, with a <state>.lock object, so that two
# backups or restores never run at the same time.
# Usage: source it after setting BUCKET and OBJECT and defining die, then call lock_state and unlock_state.

LOCK_HELP='see "Remove a leftover lock" in platform/README.md.'
# lock_id is set while this command may hold the lock; lock_etag once it surely does.
lock_id="" lock_etag="" lock_info=""

# adopt_lock: reads the lock into lock_info, and takes it over if this command created it but never got the answer.
adopt_lock() {
  local etag
  lock_info=""
  etag=$(oci --profile ADMIN os object head -bn "$BUCKET" --name "$OBJECT.lock" 2>/dev/null | jq -r '.etag // empty')
  [[ -n "$etag" ]] || return 1
  lock_info=$(oci --profile ADMIN os object get -bn "$BUCKET" --name "$OBJECT.lock" --if-match "$etag" --file - 2>/dev/null)
  [[ -n "$lock_id" && "$(jq -r '.ID // empty' <<<"$lock_info" 2>/dev/null)" == "$lock_id" ]] || return 1
  lock_etag="$etag"
}

# lock_state <operation>: creates the lock, or stops through die if another command holds it.
lock_state() {
  local info errors output holder
  info=$(mktemp) && errors=$(mktemp) || die "Cannot create temporary files."
  lock_id=$(</proc/sys/kernel/random/uuid)
  # The same fields as Terraform's own lock.
  jq -n --arg id "$lock_id" --arg operation "$1" --arg path "$OBJECT" \
    '{ID: $id, Operation: $operation, Created: (now | todate), Path: $path}' >"$info"
  output=$(oci --profile ADMIN os object put -bn "$BUCKET" --name "$OBJECT.lock" --file "$info" --no-overwrite \
    2>"$errors")
  # The CLI also exits 0 when the object already exists; only an etag proves that this command created it.
  lock_etag=$(jq -r '.etag // empty' <<<"$output" 2>/dev/null)
  output=$(<"$errors")
  rm -f "$info" "$errors"
  # After a lost answer the CLI tries again and finds the lock it has just created.
  [[ -z "$lock_etag" ]] && ! adopt_lock || return 0

  lock_id=""
  case "$output" in
    *'already exists'* | *IfNoneMatchFailed*)
      holder=$(jq -r '"\(.Operation) since \(.Created)"' <<<"$lock_info" 2>/dev/null)
      die "The state in $BUCKET is locked by ${holder:-another command}. If nothing is running, $LOCK_HELP"
      ;;
    *BucketNotFound*) die "The bucket $BUCKET does not exist, or the ADMIN profile may not use it." ;;
    *)
      printf '%s\n' "$output" >&2
      die "Cannot lock the state in $BUCKET."
      ;;
  esac
}

# unlock_state: removes the lock if this command holds it; the etag keeps it from removing someone else's.
unlock_state() {
  # Stopped in the middle of lock_state: the lock may exist already.
  [[ -n "$lock_etag" ]] || { [[ -n "$lock_id" ]] && adopt_lock; } || return 0
  oci --profile ADMIN os object delete -bn "$BUCKET" --name "$OBJECT.lock" --if-match "$lock_etag" --force >/dev/null 2>&1 ||
    echo "Warning: Cannot remove the lock $OBJECT.lock; $LOCK_HELP" >&2
  lock_id="" lock_etag=""
}
