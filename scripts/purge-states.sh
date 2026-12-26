#!/usr/bin/env bash
# Permanently deletes states and all their versions from the state bucket. Shows which ones and asks first.
# Usage: purge-states.sh <platform|workload|all> [--dry-run]
set -uo pipefail

BUCKET="bucket-home-tfstate"
export SUPPRESS_LABEL_WARNING=True

# die <message>: reports why nothing was deleted and stops.
die() {
  echo "Error: $* Nothing was deleted." >&2
  exit 1
}

options=()
case "${1:-}" in
  # With the slash, so that a folder whose name starts the same way is not deleted too.
  platform | workload) options=(--prefix "$1-state/") ;;
  all) ;;
  *) die "Choose platform, workload, or all." ;;
esac
dry_run=false
[[ "${2:-}" != --dry-run ]] || dry_run=true

versions=$(oci --profile ADMIN os object list-object-versions -bn "$BUCKET" --all "${options[@]}") ||
  die "Cannot read the versions in $BUCKET."
# An empty bucket may print nothing, hence -s.
list=$(jq -rs '[.[].data[]?] | group_by(.name)[] | "  \(.[0].name): \(length) version\(if length == 1 then "" else "s" end)"' <<<"$versions") || exit 1
if [[ -z "$list" ]]; then
  echo "Nothing to delete."
  exit 0
fi
if $dry_run; then echo "Would permanently delete from $BUCKET:"; else echo "Permanently deletes from $BUCKET:"; fi
echo "$list"
if grep -qF ' workload-state/terraform.tfstate:' <<<"$list"; then
  echo "Warning: This includes the state of the workload stack. Without it Terraform no longer knows the VMs." >&2
fi

if $dry_run; then
  oci --profile ADMIN os object bulk-delete-versions -bn "$BUCKET" "${options[@]}" --dry-run
  exit
fi

read -rp "Type yes to delete: " answer
[[ "$answer" == yes ]] || die "Not confirmed."
# --force: the question above replaces the one of the CLI.
oci --profile ADMIN os object bulk-delete-versions -bn "$BUCKET" "${options[@]}" --force
