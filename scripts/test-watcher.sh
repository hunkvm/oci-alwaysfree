#!/usr/bin/env bash
# Tests that the watcher applies safe changes and never deletes a VM, and that Telegram gets the real changes.
# Usage: test-watcher.sh (inside the container)
# Offline: works on a copy in /tmp, where terraform_data stands in for the VMs.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir "$W/scripts" "$W/workload"
sed "s#/workspace#$W#g; s/oci_core_instance/terraform_data/g" "$SRC/run-watcher.sh" >"$W/scripts/run-watcher.sh"
cp "$SRC/notify-changes.sh" "$SRC/terraform-notify.sh" "$SRC/fix-owner.sh" "$W/scripts/"
export TELEGRAM_BOT_TOKEN=x TELEGRAM_CHAT_ID=1
echo 'exit 0' >"$W/scripts/preflight.sh"
echo 'echo "$1" >"$(dirname "$0")/../message"' >"$W/scripts/notify-telegram.sh"
cat >"$W/workload/main.tf" <<'TF'
variable "vms" { type = map(object({ disk = string, size = number })) }
resource "terraform_data" "this" {
  for_each         = var.vms
  input            = each.value.size
  triggers_replace = each.value.disk
}
TF

# check <name> <expected exit code> <text expected in the message> <vms>: runs the watcher once.
check() {
  local rc=0 before after
  before=$(cat "$W/workload/terraform.tfstate" 2>/dev/null || true)
  rm -f "$W/.succeeded" "$W/message"
  printf 'vms = %s\n' "$4" >"$W/workload/terraform.tfvars"
  RETRY_INTERVAL_SECONDS=10 \
    timeout 60 bash "$W/scripts/run-watcher.sh" >"$W/log" 2>&1 || rc=$?
  after=$(cat "$W/workload/terraform.tfstate" 2>/dev/null || true)
  if [[ $rc != "$2" ]] || ! tr '\n' ' ' <"$W/message" | grep -qF "$3" || ! grep -qx "<b>Attempts:</b> 1" "$W/message" || { [[ $2 == 1 ]] && [[ "$before" != "$after" ]]; }; then
    cat "$W/log"
    echo "Failed: $1 (exit $rc)"
    exit 1
  fi
  echo "Passed: $1"
}

check 'creates a VM'            0 '<b>Created</b> • <code>terraform_data.this["a"]</code>' '{ a = { disk = "1", size = 1 } }'
check 'reports no change'       0 'nothing to change'                '{ a = { disk = "1", size = 1 } }'
check 'adds a second VM'        0 '<b>Created</b> • <code>terraform_data.this["b"]</code>' '{ a = { disk = "1", size = 1 }, b = { disk = "1", size = 1 } }'
check 'shows old and new values' 0 'input.value: 1 → 3'               '{ a = { disk = "1", size = 1 }, b = { disk = "1", size = 3 } }'
# Terraform updates both VMs at once, so either can come first in the message.
check 'resizes a VM in place'   0 '• <code>terraform_data.this["a"]</code>' '{ a = { disk = "1", size = 2 }, b = { disk = "1", size = 1 } }'
check 'refuses to recreate a VM' 1 'this["a"]'           '{ a = { disk = "2", size = 2 }, b = { disk = "1", size = 1 }, c = { disk = "1", size = 1 } }'
check 'refuses to delete a VM'  1 'this["b"]'            '{ a = { disk = "1", size = 2 } }'

# manual <name> <expected exit code> <text expected in the message> <terraform args...>: runs terraform-notify.sh.
# An empty text means that no message may be sent.
manual() {
  local name=$1 want=$2 text=$3 rc=0
  shift 3
  rm -f "$W/message"
  bash "$W/scripts/terraform-notify.sh" workload "$@" >"$W/log" 2>&1 </dev/null || rc=$?
  if [[ $rc != "$want" ]] || { [[ -n "$text" ]] && ! tr '\n' ' ' <"$W/message" | grep -qF "$text"; } || { [[ -z "$text" ]] && [[ -e "$W/message" ]]; }; then
    cat "$W/log" "$W/message" 2>/dev/null
    echo "Failed: $name (exit $rc)"
    exit 1
  fi
  echo "Passed: $name"
}

printf 'vms = { a = { disk = "1", size = 2 }, b = { disk = "1", size = 1 } }\n' >"$W/workload/terraform.tfvars"
manual 'stays silent without changes'   0 ''                                 apply -auto-approve
manual 'stays silent when not approved' 1 ''                                 destroy
manual 'keeps quotes in arguments'      0 '<b>Deleted</b> • <code>terraform_data.this["b"]</code>' destroy -auto-approve '-target=terraform_data.this["b"]'
cat >"$W/workload/broken.tf" <<'TF'
resource "terraform_data" "broken" {
  depends_on = [terraform_data.this]
  provisioner "local-exec" { command = "exit 1" }
}
TF
manual 'reports a partly failed apply'  1 'apply failed'                     apply -auto-approve
rm "$W/workload/broken.tf"
manual 'reports a destroy'              0 '• <code>terraform_data.this["a"]</code>' destroy -auto-approve

# Checks the whole message for realistic OCI states: only what changed, rules in any order, no secrets.
mkdir "$W/bin"
echo 'cat "$AFTER"' >"$W/bin/terraform"
chmod +x "$W/bin/terraform"
# state <ssh rules> <vm ocpus> <secret>: prints a state file.
state() {
  jq -n --argjson ssh "$1" --argjson ocpus "$2" --arg secret "$3" '
    {source: "0.0.0.0/0", protocol: "17"} as $udp | {resources: [
      {mode: "managed", type: "oci_core_default_security_list", name: "this", instances: [{attributes: {display_name: "sl", time_created: $secret, ingress_security_rules: ($ssh + [$udp])}}]},
      {mode: "managed", type: "oci_core_instance", name: "this", instances: [{index_key: "arm-1", attributes: {display_name: "vm", shape: "A1", public_ip: "1.2.3.4", password: $secret, shape_config: [{ocpus: $ocpus}]}, sensitive_attributes: [[{type: "get_attr", value: "password"}]]}]}]}'
}
# message <name> <log lines> <state before> <state after> <expected body>: runs notify-changes.sh.
message() {
  printf '%s\n' "$2" >"$W/log"
  echo "$3" >"$W/before"
  echo "$4" >"$W/after"
  AFTER="$W/after" PATH="$W/bin:$PATH" bash "$W/scripts/notify-changes.sh" "$W/log" "$W/before" title
  diff <(sed '1,/^<b>Time:/d; /^$/d' "$W/message") <(printf '%s\n' "$5") || { echo "Failed: $1"; exit 1; }
  echo "Passed: $1"
}
ssh24='[{"protocol":"6","source":"10.0.0.0/24","description":""}]'
ssh25='[{"protocol":"6","source":"10.0.0.0/25","description":""}]'
sl='oci_core_default_security_list.this' vm='oci_core_instance.this["arm-1"]'
message 'shows only the changed rule' "$sl: Modifications complete after 1s [id=x]" "$(state "$ssh24" 2 a)" "$(state "$ssh25" 2 b)" \
  "<b>Resources:</b> 1 updated
<b>Updated</b>
• <code>$sl</code> (sl)
    ingress_security_rules.source: 10.0.0.0/24 → 10.0.0.0/25"
message 'shows a removed rule' "$sl: Modifications complete after 1s [id=x]" "$(state "$ssh24" 2 a)" "$(state '[]' 2 a)" \
  "<b>Resources:</b> 1 updated
<b>Updated</b>
• <code>$sl</code> (sl)
    ingress_security_rules: removed {\"protocol\":\"6\",\"source\":\"10.0.0.0/24\"}"
message 'hides secrets' "$vm: Modifications complete after 1s [id=x]" "$(state '[]' 2 a)" "$(state '[]' 1 b)" \
  "<b>Resources:</b> 1 updated
<b>Updated</b>
• <code>$vm</code> (vm)
    password: changed (secret, not shown)
    shape_config.ocpus: 2 → 1"
message 'describes a new VM' "$vm: Creation complete after 1s [id=x]" '{}' "$(state '[]' 2 a)" \
  "<b>Resources:</b> 1 created
<b>Created</b>
• <code>$vm</code> (vm)
    shape: A1
    ocpus: 2
    public_ip: 1.2.3.4"
message 'names a deleted VM' "$vm: Destruction complete after 1s" "$(state '[]' 2 a)" '{}' "<b>Resources:</b> 1 deleted
<b>Deleted</b>
• <code>$vm</code> (vm)"
message 'works without the old state' "$vm: Modifications complete after 1s [id=x]" '' "$(state '[]' 2 a)" "<b>Resources:</b> 1 updated
<b>Updated</b>
• <code>$vm</code> (vm)"
message 'counts each kind of change' "$vm: Destruction complete after 1s
$sl: Modifications complete after 1s [id=x]
$vm: Creation complete after 1s [id=x]" '' '' "<b>Resources:</b> 1 created, 1 updated, 1 deleted
<b>Created</b>
• <code>$vm</code>
<b>Updated</b>
• <code>$sl</code>
<b>Deleted</b>
• <code>$vm</code>"

# Without Telegram settings everything still runs, only without messages.
# An empty value counts as not set, like in .env.example.
export TELEGRAM_BOT_TOKEN='' TELEGRAM_CHAT_ID=''
printf 'vms = { a = { disk = "1", size = 1 } }\n' >"$W/workload/terraform.tfvars"
rm -f "$W/.succeeded" "$W/message"
RETRY_INTERVAL_SECONDS=10 timeout 60 bash "$W/scripts/run-watcher.sh" >"$W/log" 2>&1 &&
  [[ -e "$W/.succeeded" && ! -e "$W/message" ]] && grep -q 'without notifications' "$W/log" && ! grep -qE '^(Error|Warning): ' "$W/log" && grep -qE '^Attempt #1 started at [0-9-]{10} [0-9:]{8} UTC: ' "$W/log" ||
  { cat "$W/log"; echo 'Failed: watcher runs without Telegram'; exit 1; }
echo 'Passed: watcher runs without Telegram'
manual 'manual destroy runs without Telegram' 0 '' destroy -auto-approve
