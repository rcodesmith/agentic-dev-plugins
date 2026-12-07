#!/bin/bash
# Lists sandbox containers created by this pattern, across ALL projects using it
# (matched by the devcontainer-config filename convention, the same way cleanup.sh
# does), running and stopped. Unrelated devcontainers are left out.
#
# Usage: list.sh [--running]
set -euo pipefail

ALL_FLAG=(-a)

while [ "$#" -gt 0 ]; do
    case "$1" in
        --running)
            ALL_FLAG=()
            shift
            ;;
        *)
            echo "list.sh: unknown argument: $1" >&2
            echo "Usage: podman-sandbox-list [--running]" >&2
            exit 1
            ;;
    esac
done

IDS="$(podman ps ${ALL_FLAG[@]+"${ALL_FLAG[@]}"} --format '{{.ID}}')"

if [ -z "$IDS" ]; then
    echo "No sandbox containers found."
    exit 0
fi

# Labels come from `podman inspect`: in `podman ps --format`, .Labels is a flat
# string on podman 6, so it can't be indexed. Tab-separated so project paths with
# spaces stay in one column; the config file column is only there to filter on.
# shellcheck disable=SC2086  # IDS is a whitespace-separated list of container IDs
ROWS="$(podman inspect --format \
    '{{printf "%.12s" .ID}}	{{.State.Status}}	{{index .Config.Labels "devcontainer.local_folder"}}	{{index .Config.Labels "devcontainer.config_file"}}' \
    $IDS \
    | awk -F'\t' '$4 ~ /\.devcontainer-podman-sandbox\/devcontainer\.json$/ { print $1 "\t" $2 "\t" $3 }')"

if [ -z "$ROWS" ]; then
    echo "No sandbox containers found."
    exit 0
fi

{
    printf 'CONTAINER ID\tSTATUS\tPROJECT\n'
    printf '%s\n' "$ROWS"
} | column -t -s $'\t'
