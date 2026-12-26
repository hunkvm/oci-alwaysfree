#!/usr/bin/env bash
# Checks the configuration, keys, and OCI authentication of a stack. Read-only.
# Usage: preflight.sh <workload|platform>
set -uo pipefail

# The OCI config profile each stack's Terraform code uses.
STACK="${1:-}"
case "$STACK" in
    workload) PROFILE="DEFAULT" ;;
    platform) PROFILE="ADMIN" ;;
    *) echo "Usage: preflight.sh workload|platform" >&2; exit 1 ;;
esac

# The folder Terraform runs in, so relative paths in terraform.tfvars resolve the same way.
cd "$(dirname "${BASH_SOURCE[0]}")/../$STACK" || exit 1

pass=0
warn=0
fail=0

ok()   { pass=$((pass + 1)); echo "$1"; }
skip() { warn=$((warn + 1)); echo "Warning: $1" >&2; }
die()  { fail=$((fail + 1)); echo "Error: $1" >&2; }

# --- Terraform ---
if command -v terraform &>/dev/null; then
    ok "Terraform found: $(terraform version | head -1)"
else
    die "Terraform not found inside container"
fi

# --- OCI CLI ---
if command -v oci &>/dev/null; then
    ok "OCI CLI found: $(oci --version 2>&1 | head -1)"
else
    die "OCI CLI not found inside container"
fi

# --- OCI config ---
# ./.oci is mounted at /root/.oci.
OCI_CONFIG="${OCI_CLI_CONFIG_FILE:-$HOME/.oci/config}"

# Reads only this stack's profile; other profiles may come first.
profile=$(tr -d '\r' 2>/dev/null <"$OCI_CONFIG" | awk -v name="[$PROFILE]" '/^[[:space:]]*\[/ { found = ($1 == name); next } found')
profile_value() { sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" <<<"$profile" | head -1 | sed -E 's/[[:space:]]+$//'; }

if [[ -f "$OCI_CONFIG" ]]; then
    ok "OCI config found: $OCI_CONFIG"

    for field in user fingerprint tenancy key_file region; do
        val=$(profile_value "$field")
        if [[ -z "$val" ]]; then
            die "Config [$PROFILE] missing '$field'"
        elif [[ "$val" == *"REPLACE_ME"* || "$val" == *"REPLACE_WITH_"* ]]; then
            die "Config [$PROFILE] field '$field' still has placeholder value"
        else
            ok "Config [$PROFILE] has '$field'"
        fi
    done

    key_file=$(profile_value key_file | sed "s|~|$HOME|")
    if [[ -n "$key_file" && -f "$key_file" ]]; then
        ok "Private key exists: $key_file"

        if awk '
            /^-----END (ENCRYPTED |RSA )?PRIVATE KEY-----[[:space:]]*$/ { end_line = NR }
            NF { last_content_line = NR }
            END { exit !(end_line > 0 && last_content_line == end_line) }
        ' "$key_file"; then
            ok "Private key PEM format is clean"
        else
            die "Private key lacks a supported PEM footer or has trailing data"
        fi

        perms=$(stat -c '%a' "$key_file" 2>/dev/null || echo "unknown")
        if [[ "$perms" == "600" || "$perms" == "400" ]]; then
            ok "Private key permissions: $perms"
        else
            skip "Private key permissions are $perms (fix: run shell, then: chmod 600 $key_file)"
        fi
    elif [[ -n "$key_file" ]]; then
        die "Private key not found: $key_file"
    fi
else
    die "OCI config not found at $OCI_CONFIG (copy .oci/config.example to it)"
fi

# --- SSH key ---
# Only the VMs need it.
if [[ "$STACK" == workload ]]; then
    ssh_path=""
    if [[ -f "terraform.tfvars" ]]; then
        ssh_path=$(awk -F '"' '/^[[:space:]]*ssh_public_key_path[[:space:]]*=/ { print $2; exit }' terraform.tfvars 2>/dev/null || true)
        if [[ "$ssh_path" == \~/* ]]; then
            ssh_path="$HOME/${ssh_path:2}"
        fi
    fi
    ssh_path="${ssh_path:-$HOME/.ssh/id_ecdsa.pub}"

    if [[ -f "$ssh_path" ]]; then
        ok "SSH public key found: $ssh_path"
    else
        die "SSH public key not found: $ssh_path (run: keygen ssh)"
    fi
fi

# --- terraform.tfvars ---
if [[ -f "terraform.tfvars" ]]; then
    ok "$STACK/terraform.tfvars exists"

    if [[ "$STACK" == workload ]]; then
        if grep -qE '^[[:space:]]*compartment_id[[:space:]]*=[[:space:]]*"ocid1\.' terraform.tfvars 2>/dev/null \
           && ! grep -qE '^[[:space:]]*compartment_id[[:space:]]*=[[:space:]]*"ocid1\.tenancy\.oc1\.\.aaaa\.\.\."' terraform.tfvars 2>/dev/null; then
            ok "compartment_id is set"
        else
            die "compartment_id not set (still placeholder in workload/terraform.tfvars)"
        fi
    else
        tf_tenancy=$(awk -F '"' '/^[[:space:]]*tenancy_id[[:space:]]*=/ { print $2; exit }' terraform.tfvars)
        if [[ -n "$tf_tenancy" && "$tf_tenancy" == "$(profile_value tenancy)" ]]; then
            ok "tenancy_id matches OCI config"
        else
            die "tenancy_id does not match the tenancy in OCI config [$PROFILE]"
        fi

        for field in alert_email terraform_user_email; do
            val=$(awk -F '"' -v field="$field" '$1 ~ "^[[:space:]]*" field "[[:space:]]*=" { print $2; exit }' terraform.tfvars)
            if [[ "$val" == *@* && "$val" != *@example.com ]]; then
                ok "$field is set"
            else
                die "$field not set (still placeholder in platform/terraform.tfvars)"
            fi
        done
    fi

    if grep -qE '^[[:space:]]*region[[:space:]]*=[[:space:]]*"[a-z]+-[a-z]+-[0-9]+"' terraform.tfvars 2>/dev/null; then
        ok "region is set"

        tf_region=$(awk -F "\"" "/^[[:space:]]*region[[:space:]]*=/ { print \$2; exit }" terraform.tfvars)
        oci_region=$(profile_value region)
        if [[ "$tf_region" == "$oci_region" ]]; then
            ok "region matches OCI config: $tf_region"
        else
            die "region mismatch: $STACK/terraform.tfvars=$tf_region, OCI config=$oci_region"
        fi
    else
        die "region not set"
    fi
else
    die "$STACK/terraform.tfvars not found (copy $STACK/terraform.tfvars.example to it)"
fi

# --- OCI authentication ---
if command -v oci &>/dev/null && [[ -f "$OCI_CONFIG" ]] && [[ -n "$profile" && "$profile" != *REPLACE_ME* ]]; then
    echo "Testing OCI API authentication..."
    if oci --profile "$PROFILE" iam region list --query 'data[0].name' --raw-output &>/dev/null; then
        ok "OCI API authentication works"

        home_region=$(oci --profile "$PROFILE" iam region-subscription list --query 'data[?"is-home-region"] | [0]."region-name"' --raw-output 2>/dev/null)
        if [[ -z "$home_region" ]]; then
            die "Could not determine the tenancy home region"
        elif [[ "$home_region" == "${tf_region:-}" ]]; then
            ok "Region is the tenancy home region"
        else
            die "Region ${tf_region:-unset} is not the home region ($home_region); storage there is billed"
        fi

        if [[ "$STACK" == platform ]]; then
            message=$(bash ../scripts/backup-platform.sh --check)
            case $? in
                0) ok "State backup: $message" ;;
                2) skip "State backup: $message" ;;
                *) die "State backup: $message" ;;
            esac
        fi
    else
        die "OCI API authentication failed (check [$PROFILE] in .oci/config, its key, and that its public key is uploaded to the OCI Console)"
    fi
fi

# --- Summary ---
summary="$pass passed, $warn warnings, $fail failed"

if ((fail > 0)); then
    echo "Error: Preflight failed: $summary. Fix the errors above before running Terraform." >&2
    exit 1
else
    echo "Preflight passed: $summary. Next: run $STACK init, then $STACK plan."
    exit 0
fi
