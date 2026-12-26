#!/usr/bin/env bash
# Lists the versions of each state in the state bucket, newest first, and marks the latest one.
# Usage: list-versions.sh [--all]
# Shows the 5 newest versions of each state and whether it is locked; --all shows every version, locks included.
set -uo pipefail

BUCKET="bucket-home-tfstate"
export SUPPRESS_LABEL_WARNING=True
limit=5
[[ "${1:-}" != --all ]] || limit=1000000

versions=$(oci --profile ADMIN os object list-object-versions -bn "$BUCKET" --all) || {
  echo "Error: Cannot read the versions in $BUCKET." >&2
  exit 1
}
# An empty bucket may print nothing, hence -s. A state is deleted if its newest version is a delete marker.
jq -rs --argjson limit "$limit" '
  def pad($n): tostring | . + (" " * ([$n - length, 0] | max));
  def row($status; $modified; $size; $id): "  " + ($status | pad(9)) + ($modified | pad(21)) + ($size | pad(9)) + $id;
  [.[].data[]?] | if length == 0 then "The bucket is empty." else
    group_by(.name)[] | sort_by(.["time-modified"]) | reverse | length as $total |
    # Every lock and unlock leaves a version behind, so only the current status matters.
    if $limit < 1000 and (.[0].name | endswith(".lock")) then
      "\(.[0].name): " + if .[0]["is-delete-marker"] then "not locked"
        else "locked since \(.[0]["time-modified"][:19] | sub("T"; " ")) UTC" end, ""
    else
    "\(.[0].name): \($total) version\(if $total == 1 then "" else "s" end)",
    row("STATUS"; "MODIFIED (UTC)"; "SIZE"; "VERSION ID"),
    (to_entries[:$limit][] | .key as $i | .value | row(
      if .["is-delete-marker"] then "deleted" elif $i == 0 then "latest" else "old" end;
      (.["time-modified"] // "")[:19] | sub("T"; " ");
      if .["is-delete-marker"] then "-" else "\((.size // 0) / 1024 | ceil) KB" end;
      .["version-id"])),
    (if $total > $limit then "  \($total - $limit) older not shown; add --all to see them" else empty end),
    "" end
  end' <<<"$versions"
