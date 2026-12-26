#!/usr/bin/env bash
# Lets the workload stack use terraform-user: uploads the API key made by keygen default, and tests it.
# Usage: setup-user.sh (after platform apply and keygen default)
# Prints what to set in .oci/config and workload/terraform.tfvars, but does not change them. Safe to run again.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

CONFIG="${OCI_CLI_CONFIG_FILE:-$HOME/.oci/config}"
KEY="$HOME/.oci/default_key.pem"
TFVARS="workload/terraform.tfvars"
BUCKET="bucket-home-tfstate"
export SUPPRESS_LABEL_WARNING=True

# die <message>: reports the error and stops.
die() {
  echo "Error: $*" >&2
  exit 1
}

# profile_value <profile> <field>: prints a field of a profile in .oci/config.
profile_value() {
  tr -d '\r' <"$CONFIG" | awk -v name="[$1]" '/^[[:space:]]*\[/ { found = ($1 == name); next } found' |
    sed -nE "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" | head -1 | sed -E 's/[[:space:]]+$//'
}

# --- Checks ---
[[ -f "$CONFIG" ]] || die ".oci/config not found. Copy .oci/config.example to it and fill in [ADMIN]."
[[ -f "$KEY" ]] || die ".oci/default_key.pem not found. Run: keygen default."
tenancy=$(profile_value ADMIN tenancy)
region=$(profile_value ADMIN region)
[[ "$tenancy" == ocid1.tenancy.* && -n "$region" ]] || die "The ADMIN profile in .oci/config has no tenancy or region."

user=$(terraform -chdir=platform output -raw terraform_user_id 2>/dev/null)
compartment=$(terraform -chdir=platform output -raw workload_compartment_id 2>/dev/null)
[[ "$user" == ocid1.user.* && "$compartment" == ocid1.compartment.* ]] || die "The platform stack has no outputs. Run: platform apply."

# --- API key ---
# Both come from the private key, so they always belong together.
public_key=$(openssl pkey -in "$KEY" -pubout) || die "Cannot read $KEY."
fingerprint=$(openssl pkey -in "$KEY" -pubout -outform DER | openssl md5 -c | awk '{ print $2 }')
echo "Using the key $KEY"

keys=$(oci --profile ADMIN iam user api-key list --user-id "$user") || die "Cannot list the API keys of terraform-user."
if grep -qF "$fingerprint" <<<"$keys"; then
  echo "Already uploaded: $fingerprint"
else
  oci --profile ADMIN iam user api-key upload --user-id "$user" --key "$public_key" >/dev/null ||
    die "Cannot upload the key. A user can have at most 3 API keys."
  echo "Uploaded the key of terraform-user: $fingerprint"
fi

# --- Test of the new profile ---
test_config=$(mktemp)
errors=$(mktemp)
trap 'rm -f "$test_config" "$errors"' EXIT
fields="user=$user
fingerprint=$fingerprint
tenancy=$tenancy
region=$region
key_file=$KEY"
printf '[DEFAULT]\n%s\n' "$fields" >"$test_config"

echo "Testing the key; a new one can take a few minutes to work..."
for attempt in {1..20}; do
  oci --config-file "$test_config" --profile DEFAULT os object list -bn "$BUCKET" >/dev/null 2>"$errors" && break
  if ((attempt == 20)); then
    cat "$errors" >&2
    die "The key still does not work. Run this again later; it uses the same key."
  fi
  sleep 15
done
if oci --config-file "$test_config" --profile DEFAULT os object head -bn "$BUCKET" --name platform-state/terraform.tfstate >/dev/null 2>&1; then
  die "terraform-user can read the platform state, which only admins may do. Run: platform apply."
fi

# --- Settings ---
# Both files belong to the user, so this only prints what to set.
matches=true
while IFS='=' read -r field value; do
  [[ "$(profile_value DEFAULT "$field")" == "$value" ]] || matches=false
done <<<"$fields"
if $matches; then
  echo "Already set: the DEFAULT profile in .oci/config uses terraform-user."
else
  echo "The key works. Set in .oci/config, under [DEFAULT]:"
  sed 's/^/  /' <<<"$fields"
fi

current=$(awk -F '"' '/^[[:space:]]*compartment_id[[:space:]]*=/ { print $2; exit }' "$TFVARS" 2>/dev/null)
if [[ "$current" == "$compartment" ]]; then
  echo "Already set: compartment_id in $TFVARS is cmp-home-workload."
else
  [[ -f "$TFVARS" ]] || echo "There is no $TFVARS yet: copy $TFVARS.example to it."
  echo "Set in $TFVARS:"
  echo "  compartment_id = \"$compartment\""
  # terraform-user can only manage cmp-home-workload, and Terraform recreates VMs whose compartment changes.
  [[ -z "$current" || "$current" == *... ]] ||
    echo "Warning: It is another compartment now. If that one still holds VMs, move them first, see platform/README.md." >&2
fi
echo "Next: run workload preflight."
