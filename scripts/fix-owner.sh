#!/usr/bin/env bash
# Gives the files that the container created as root back to the owner of the project, so editors and ssh can use them.
# Usage: fix-owner.sh (run-command.sh and run-watcher.sh run it when they end)
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

# On Windows the mounted files belong to root anyway, so there is nothing to do.
owner=$(stat -c '%u' compose.yml 2>/dev/null)
[[ "${owner:-0}" != 0 ]] || exit 0
# -h changes the links in .terraform, not the provider cache they point to. .succeeded may not exist.
chown -hR --reference=compose.yml .oci .ssh platform workload .succeeded 2>/dev/null
exit 0
