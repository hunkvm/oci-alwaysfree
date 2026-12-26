#!/usr/bin/env bash
# Tells Telegram what terraform apply or destroy changed: each resource, with old and new values.
# Usage: notify-changes.sh <log file> <state before the run> <title> [always] (in the stack's folder)
# The first line of the title is shown in bold; further lines explain it.
# Exit 3 = nothing changed; then it sends nothing, except with "always".
# Optional environment variables: ATTEMPTS, STARTED (epoch seconds).
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log="$1" before="$2" title="$3" always="${4:-}"

# The log without colors and carriage returns.
plain=$(sed -E 's/\x1b\[[0-9;]*m//g; s/\r//g' "$log")
# The lines Terraform prints once a resource is done.
changes=$(sed -nE '
  s/^(.+): Creation complete after .*/created \1/p
  s/^(.+): Modifications complete after .*/updated \1/p
  s/^(.+): Destruction complete after .*/deleted \1/p' <<<"$plain")
[[ -n "$changes" || "$always" == always ]] || exit 3
# Telegram is optional: without its settings there is nothing to send.
[[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]] || exit 0

after=$(mktemp)
trap 'rm -f "$after"' EXIT

# html: escapes the text on stdin for Telegram.
html() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }

# describe <state before> <state after>: lists the changes by kind, with old and new values.
describe() {
  jq -nr --arg changes "$changes" --slurpfile before "$1" --slurpfile after "$2" '
  # Returns {address: {attributes, secrets}}; secrets lists the names of the attributes that hold one.
  def resources: [.resources[]? | select(.mode == "managed") | . as $r | .instances[] | select(.deposed == null) | {
      key: ((if $r.module then $r.module + "." else "" end) + $r.type + "." + $r.name + (if .index_key == null then "" else "[\(.index_key | tojson)]" end)),
      value: {attributes, secrets: [.sensitive_attributes[]?[0].value]}
    }] | from_entries;
  def html: gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
  def blank: . == null or . == "" or . == [] or . == {};
  def text: walk(if type == "object" then with_entries(select(.value | blank | not)) else . end)
    | if blank then "none" elif type == "string" then . else tojson end
    | if length > 200 then .[:200] + "…" else . end;
  # Lists are compared as sets, because OCI returns rules in any order.
  def diff($old; $new; $path):
    if $old == $new or ([$old, $new] | all(blank)) then empty
    elif [$old, $new] | all(type == "object") then
      ($old + $new | keys[]) as $k | select($k | test("^(time_|etag$)") | not) | diff($old[$k]; $new[$k]; $path + [$k])
    elif [$old, $new] | all(type == "array") then
      ($old - $new) as $gone | ($new - $old) as $added |
      if ($gone | length) == 1 and ($added | length) == 1 then diff($gone[0]; $added[0]; $path)
      else ($gone[] | "  \($path | join(".")): removed \(text)"), ($added[] | "  \($path | join(".")): added \(text)") end
    else "  \($path | join(".")): \($old | text) → \($new | text)" end;
  ($before[0] | resources) as $old | ($after[0] | resources) as $new |
  [$changes | split("\n")[] | capture("^(?<action>[a-z]+) (?<address>.+)$")] as $all |
  (["created", "<b>Created</b>"], ["updated", "<b>Updated</b>"], ["deleted", "<b>Deleted</b>"]) as [$action, $heading] |
  [$all[] | select(.action == $action)] | select(length > 0) | "", $heading, (.[] |
  .address as $address | $old[$address] as $o | $new[$address] as $n |
  (if $action == "deleted" then $o else $n end | .attributes // {}) as $now |
  "• <code>\($address | html)</code>" + ($now | .display_name // .name | if blank then "" else " (\(html))" end),
  (if $action == "created" then
    ($now | {shape, ocpus: .shape_config[0]?.ocpus, memory_in_gbs: .shape_config[0]?.memory_in_gbs, cidr_block, public_ip, private_ip, nat_ip}
      | to_entries[] | select(.value | blank | not) | "  \(.key): \(.value)")
  elif $action == "updated" and $o and $n then
    ($o.secrets + $n.secrets | unique) as $secrets |
    ($secrets[] | select($o.attributes[.] != $n.attributes[.]) | "  \(.): changed (secret, not shown)"),
    diff($o.attributes | del(.[$secrets[]]); $n.attributes | del(.[$secrets[]]); [])
  else empty end | "  " + html))'
}
details=""
if [[ -n "$changes" ]]; then
  terraform state pull >"$after" 2>/dev/null
  # If a state cannot be read, the list has only the addresses.
  details=$(describe "$before" "$after" 2>/dev/null) || details=$(describe /dev/null /dev/null)
fi

# For example "1 created, 2 updated"; leaves out the zeros.
counts=$(awk 'NF { n[$1]++ } END { for (i = split("created updated deleted", a); i; i--) if (n[a[i]]) s = n[a[i]] " " a[i] (s ? ", " s : ""); print s }' <<<"$changes")
error=$(sed -nE 's/^[│ ]*Error: (.+)/\1/p' <<<"$plain" | head -1)

explanation=""
[[ "$title" != *$'\n'* ]] || explanation=$'\n'"${title#*$'\n'}"
message="<b>$(html <<<"${title%%$'\n'*}")</b>$(html <<<"$explanation")"
message+=$'\n\n'"<b>Time:</b> $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
if [[ -n "${STARTED:-}" ]]; then
  seconds=$(($(date +%s) - STARTED))
  duration="$((seconds % 3600 / 60))m $((seconds % 60))s"
  ((seconds < 3600)) || duration="$((seconds / 3600))h $duration"
  message+=$'\n'"<b>Duration:</b> $duration"
fi
[[ -z "$counts" ]] || message+=$'\n'"<b>Resources:</b> $counts"
[[ -z "${ATTEMPTS:-}" ]] || message+=$'\n'"<b>Attempts:</b> $ATTEMPTS"
[[ -z "$error" ]] || message+=$'\n'"<b>Error:</b> $(html <<<"${error:0:300}")"
[[ -z "$details" ]] || message+=$'\n'"$details"

# Telegram rejects messages over 4096 characters. Cutting between lines never splits a tag.
message=$(awk '{ n += length + 1 } n > 3900 { print "… The rest does not fit in one message."; exit } { print }' <<<"$message")
bash "$SCRIPTS/notify-telegram.sh" "$message" || echo "Warning: Telegram notification failed." >&2
exit 0
