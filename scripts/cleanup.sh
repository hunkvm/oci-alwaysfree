#!/usr/bin/env bash
# Deletes the local keys, the local state files of both stacks, the settings, the Terraform cache, or all of them.
# Shows what it deletes and asks first.
# Usage: cleanup.sh <keys|state|config|cache|all> [--dry-run]
# config means .env, .oci/config with its backups, and the tfvars files of both stacks.
# cache means .terraform of both stacks and the provider cache, which is a Docker volume. Not .terraform.lock.hcl.
# It also includes .succeeded, which keeps the watcher from running again.
# Refuses to delete a state that still lists resources. Changes nothing in OCI.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
shopt -s nullglob

# die <message>: reports why nothing was deleted and stops.
die() {
  echo "Error: $* Nothing was deleted." >&2
  exit 1
}

target="${1:-}"
dry_run=false
[[ "${2:-}" != --dry-run ]] || dry_run=true

# require_unused <stack> <file>: stops if the state file lists resources or cannot be read.
require_unused() {
  local count
  count=$(jq -er '[.resources[]? | select(.mode == "managed")] | length' "$2" 2>/dev/null) ||
    die "$2 is not a valid state file. Check it, then delete it yourself."
  ((count == 0)) || die "$2 still lists $count resource(s), and Terraform would lose track of them.
Run $1 destroy first, or delete the file yourself if you are sure that you do not need it."
}

# --- What to delete ---
files=() api_keys=()
if [[ "$target" == state || "$target" == all ]]; then
  for stack in platform workload; do
    [[ ! -e "$stack/.terraform.tfstate.lock.info" ]] || die "Terraform is using the state of $stack, or was killed while it did."
    # Also finds errored.tfstate, which Terraform leaves behind when it cannot save a state.
    states=("$stack"/*.tfstate)
    backups=("$stack"/*.tfstate.backup "$stack"/*.tfstate.*.backup)
    for file in "${states[@]}"; do
      [[ ! -s "$file" ]] || require_unused "$stack" "$file"
    done
    # Backups normally list resources that are gone by now. Without a current state they may be the only copy.
    if [[ ! -s "$stack/terraform.tfstate" ]]; then
      for file in "${backups[@]}"; do
        [[ ! -s "$file" ]] || require_unused "$stack" "$file"
      done
    fi
    files+=("${states[@]}" "${backups[@]}")
  done
fi
if [[ "$target" == keys || "$target" == all ]]; then
  for file in .ssh/id_ecdsa .ssh/id_ecdsa.pub .oci/{admin,default}_key.pem .oci/{admin,default}_key_public.pem; do
    [[ ! -e "$file" ]] || files+=("$file")
  done
  for name in admin default; do
    [[ -f ".oci/${name}_key_public.pem" ]] || continue
    fingerprint=$(openssl pkey -pubin -in ".oci/${name}_key_public.pem" -outform DER 2>/dev/null | openssl md5 -c | awk '{ print $2 }')
    api_keys+=("$name: $fingerprint")
  done
fi
settings=()
if [[ "$target" == config || "$target" == all ]]; then
  # The example files stay: none of these patterns match them.
  for file in .env .oci/config .oci/config.*backup {platform,workload}/terraform.tfvars {platform,workload}/*.auto.tfvars; do
    [[ ! -e "$file" ]] || settings+=("$file")
  done
  files+=("${settings[@]}")
fi
cache=()
if [[ "$target" == cache || "$target" == all ]]; then
  for stack in platform workload; do
    [[ ! -d "$stack/.terraform" ]] || cache+=("$stack/.terraform")
  done
  # Only the contents: the folder itself is where the volume is mounted.
  [[ -z "${TF_PLUGIN_CACHE_DIR:-}" ]] || cache+=("$TF_PLUGIN_CACHE_DIR"/*)
  files+=("${cache[@]}")
  [[ ! -e .succeeded ]] || files+=(.succeeded)
fi

if ((${#files[@]} == 0)); then
  echo "Nothing to delete."
  exit 0
fi
if $dry_run; then echo "Would permanently delete from this machine:"; else echo "Permanently deletes from this machine:"; fi
printf '  %s\n' "${files[@]}"
[[ ! -e .ssh/id_ecdsa || "$target" != @(keys|all) ]] ||
  echo "Warning: Without .ssh/id_ecdsa you can no longer SSH into VMs created with it." >&2
[[ ! -e .oci/admin_key.pem || "$target" != @(keys|all) ]] ||
  echo "Warning: Without .oci/admin_key.pem the platform commands stop working until you upload a new key." >&2
((${#settings[@]} == 0)) ||
  echo "Warning: Git does not keep the settings files. You will have to fill them in again from their example files." >&2
! $dry_run || exit 0

# --- Deletion ---
read -rp "Type yes to delete: " answer
[[ "$answer" == yes ]] || die "Not confirmed."
rm -rf -- "${files[@]}" || {
  echo "Error: Some of them could not be deleted." >&2
  exit 1
}
echo "Deleted ${#files[@]} item(s)."
((${#cache[@]} == 0)) || echo "Run init again on a stack before you use it; it downloads the providers."
if ((${#api_keys[@]})); then
  echo "If these API keys were uploaded, OCI still accepts them. Delete them in the Console, under API Keys of their user:"
  printf '  %s\n' "${api_keys[@]}"
fi
