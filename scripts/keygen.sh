#!/usr/bin/env bash
# Creates one keypair: the SSH key of the VMs, or the API key of a profile. Never overwrites a key.
# Prints what to set in .oci/config, but does not change that file.
# Usage: keygen.sh <ssh|admin|default>
set -euo pipefail

OCI_DIR="/root/.oci"
SSH_DIR="/root/.ssh"
name="${1:-}"

case "$name" in
  ssh)
    mkdir -p "$SSH_DIR"
    if [[ -f "$SSH_DIR/id_ecdsa" ]]; then
      echo "Already exists: $SSH_DIR/id_ecdsa"
    else
      # ECDSA P-256 works in FIPS mode, unlike ed25519.
      ssh-keygen -t ecdsa -b 256 -N "" -C "oci-alwaysfree" -f "$SSH_DIR/id_ecdsa" >/dev/null
      echo "Created $SSH_DIR/id_ecdsa and id_ecdsa.pub"
    fi
    exit 0
    ;;
  admin | default) ;;
  *) echo "Usage: keygen.sh <ssh|admin|default>" >&2; exit 1 ;;
esac

# --- API keypair ---
profile="${name^^}"
key="$OCI_DIR/${name}_key.pem"
public_key="$OCI_DIR/${name}_key_public.pem"
mkdir -p "$OCI_DIR"
if [[ -f "$key" ]]; then
  echo "Already exists: $key"
else
  (umask 077 && openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$key" 2>/dev/null)
  echo "Created $key"
fi
openssl pkey -in "$key" -pubout -out "$public_key"
# OCI identifies the key by the MD5 of its public key in DER format.
fingerprint=$(openssl pkey -in "$key" -pubout -outform DER | openssl md5 -c | awk '{ print $2 }')

# --- OCI config ---
# Only prints what to set: .oci/config is the user's own file.
config="$OCI_DIR/config"
current=$(tr -d '\r' 2>/dev/null <"$config" | awk -v name="[$profile]" '/^[[:space:]]*\[/ { found = ($1 == name); next } found') || true
if [[ "$name" == default ]]; then
  echo "With the platform stack, run next: platform setup-user. It uploads the key and prints what to set."
  echo "Without it, do both yourself:"
fi
echo "Public key to upload to OCI: $public_key"
if grep -qE "^[[:space:]]*fingerprint[[:space:]]*=[[:space:]]*$fingerprint[[:space:]]*$" <<<"$current"; then
  echo "Already set: the $profile profile in .oci/config uses this key."
else
  [[ -f "$config" ]] || echo "There is no .oci/config yet: copy .oci/config.example to it."
  echo "Then set in .oci/config, under [$profile]:"
  echo "  fingerprint=$fingerprint"
  echo "  key_file=$key"
fi
