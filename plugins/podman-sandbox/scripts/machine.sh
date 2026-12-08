#!/bin/bash
# Sizes the podman machine VM that every sandbox on this host shares: its memory, and a
# disk-backed swap file inside it.
#
# Usage: machine.sh [--memory <MiB>] [--swap <MiB>] [--yes]
#        machine.sh status
# Defaults: 6144 MiB of memory, 2048 MiB of swap. A default never shrinks a larger
# existing setting; an explicit flag sets exactly that size. --swap 0 removes the swap.
#
# With no flags, both defaults apply. With only --swap, memory is left alone, and with only
# --memory, swap is left alone.
#
# Changing memory restarts the VM, which stops every running container, so it asks first
# (--yes skips that). Changing only swap doesn't restart anything. Swap is set up before
# the restart, so a swap failure leaves memory and the running containers untouched. Both
# settings are meant to last until the machine is deleted; run this again after
# `podman machine init`.
set -euo pipefail

DEFAULT_MEMORY=6144
DEFAULT_SWAP=2048
MEMORY=""
SWAP=""
ASSUME_YES=false
STATUS_ONLY=false
OTHER_ARGS=false

usage() {
    echo "Usage: podman-sandbox-machine [--memory <MiB>] [--swap <MiB>] [--yes]" >&2
    echo "       podman-sandbox-machine status" >&2
    exit 1
}

require_mib() {
    if ! [[ "$2" =~ ^(0|[1-9][0-9]*)$ ]]; then
        echo "$1 needs a whole number of MiB, e.g. $1 2048" >&2
        exit 1
    fi
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --memory)
            require_mib "$1" "${2:-}"
            MEMORY="$2"
            OTHER_ARGS=true
            shift 2
            ;;
        --swap)
            require_mib "$1" "${2:-}"
            SWAP="$2"
            OTHER_ARGS=true
            shift 2
            ;;
        --yes)
            ASSUME_YES=true
            OTHER_ARGS=true
            shift
            ;;
        status)
            STATUS_ONLY=true
            shift
            ;;
        *)
            usage
            ;;
    esac
done

# `status` changes nothing, so flags given with it would be silently ignored.
if [ "$STATUS_ONLY" = true ] && [ "$OTHER_ARGS" = true ]; then
    usage
fi

if [ -n "$MEMORY" ] && [ "$MEMORY" -lt 2048 ]; then
    echo "--memory is in MiB and must be at least 2048." >&2
    exit 1
fi

if ! CURRENT_MEMORY="$(podman machine inspect --format '{{.Resources.Memory}}' 2>/dev/null)"; then
    echo "No default podman machine found. Create one with: podman machine init" >&2
    echo "(On Linux, podman runs without a VM, so there is nothing to size.)" >&2
    exit 1
fi
STATE="$(podman machine inspect --format '{{.State}}')"

if [ "$STATUS_ONLY" = true ]; then
    echo "Configured memory: $CURRENT_MEMORY MiB (machine is $STATE)"
    if [ "$STATE" = running ]; then
        podman machine ssh 'free -m; df -h /var'
    fi
    exit 0
fi

# Which settings this run touches: both with no flags, otherwise only the ones named.
DO_MEMORY=true
DO_SWAP=true
if [ -n "$MEMORY" ] && [ -z "$SWAP" ]; then
    DO_SWAP=false
elif [ -z "$MEMORY" ] && [ -n "$SWAP" ]; then
    DO_MEMORY=false
fi

TARGET_MEMORY="$CURRENT_MEMORY"
if [ "$DO_MEMORY" = true ]; then
    TARGET_MEMORY="${MEMORY:-$DEFAULT_MEMORY}"
    if [ -z "$MEMORY" ] && [ "$CURRENT_MEMORY" -gt "$DEFAULT_MEMORY" ]; then
        TARGET_MEMORY="$CURRENT_MEMORY"
    fi
fi

HOST_MEMORY=""
if [ "$(uname -s)" = Darwin ]; then
    HOST_MEMORY=$(( $(sysctl -n hw.memsize) / 1048576 ))
fi
if [ -n "$HOST_MEMORY" ] && [ "$TARGET_MEMORY" -ge "$HOST_MEMORY" ]; then
    echo "$TARGET_MEMORY MiB is not less than this host's $HOST_MEMORY MiB of RAM." >&2
    exit 1
fi

# Ask before changing anything, so declining leaves both settings as they were.
RESTART=false
if [ "$CURRENT_MEMORY" -ne "$TARGET_MEMORY" ] && [ "$STATE" = running ]; then
    RESTART=true
    RUNNING="$(podman ps --format '{{.Names}}')"
    if [ -n "$RUNNING" ] && [ "$ASSUME_YES" = false ]; then
        echo "Changing memory from $CURRENT_MEMORY to $TARGET_MEMORY MiB restarts the VM and stops:"
        printf '%s\n' "$RUNNING" | sed 's/^/  /'
        REPLY=""
        read -r -p "Continue? [y/N] " REPLY || true
        case "$REPLY" in
            y|Y|yes) ;;
            *)
                echo "Nothing changed." >&2
                exit 1
                ;;
        esac
    fi
fi

# A stopped VM takes the memory change now, at no cost, so it starts with it.
if [ "$STATE" != running ]; then
    if [ "$CURRENT_MEMORY" -ne "$TARGET_MEMORY" ]; then
        podman machine set --memory "$TARGET_MEMORY"
    fi
    podman machine start
    STATE=running
fi

# Swap goes first on a running VM: it needs no restart, and if it fails, nothing has been
# stopped yet. The systemd unit brings the swap back after the memory restart below.
if [ "$DO_SWAP" = true ]; then
# $1 = size in MiB, $2 = true if the size was given explicitly.
SWAP_EXPLICIT=false
[ -n "$SWAP" ] && SWAP_EXPLICIT=true
podman machine ssh "bash -s -- ${SWAP:-$DEFAULT_SWAP} $SWAP_EXPLICIT" <<'REMOTE'
set -euo pipefail
# A function, so bash reads the whole script before sudo can consume any of its stdin.
main() {
size_mib="$1"
explicit="$2"
file=/var/swapfile
unit=var-swapfile.swap    # systemd requires this name for /var/swapfile
unit_file="/etc/systemd/system/$unit"

# Leftover from an interrupted run; remove it before measuring free space.
sudo rm -f "$file.new"

current=0
if sudo test -e "$file"; then
    current=$(( $(sudo stat -c %s "$file") / 1048576 ))
    # A default never shrinks a larger existing file.
    if [ "$explicit" = false ] && [ "$current" -gt "$size_mib" ]; then
        size_mib="$current"
    fi
    # Without our unit, the file came from elsewhere: adopt it only if it's a swap file
    # that needs no resizing.
    if [ ! -e "$unit_file" ]; then
        type="$(sudo blkid -p -s TYPE -o value "$file" || true)"
        if [ "$type" != swap ] || [ "$current" -ne "$size_mib" ]; then
            echo "$file exists in the VM but wasn't set up by this command (${current} MiB)." >&2
            echo "Leaving it alone. Check it with: podman machine ssh 'sudo ls -l $file'" >&2
            exit 1
        fi
        echo "Using the existing ${current} MiB swap file at $file."
    fi
fi

remove_unit() {
    if [ -e "$unit_file" ]; then
        sudo systemctl disable --now "$unit" || true
        sudo rm -f "$unit_file"
        sudo systemctl daemon-reload
    fi
}

if [ "$current" -ne "$size_mib" ]; then
    # Check space before removing anything. Keep 1 GiB free for the containers.
    avail=$(( $(df --output=avail -k /var | tail -1) / 1024 + current ))
    if [ "$size_mib" -gt 0 ] && [ "$avail" -lt $(( size_mib + 1024 )) ]; then
        echo "Not enough disk in the VM for ${size_mib} MiB of swap (${avail} MiB free)." >&2
        echo "See what can be reclaimed with: podman system df" >&2
        exit 1
    fi
    remove_unit
    sudo rm -f "$file"
fi

if [ "$size_mib" -eq 0 ]; then
    # Also covers a unit left behind after its file was deleted.
    remove_unit
    echo "No swap file configured."
    exit 0
fi

if ! sudo test -e "$file"; then
    # Build under a temporary name so an interrupted run can't leave a partial swap file.
    sudo dd if=/dev/zero of="$file.new" bs=1M count="$size_mib" status=none
    sudo chmod 600 "$file.new"
    sudo mkswap "$file.new" >/dev/null
    sudo mv "$file.new" "$file"
fi
# SELinux is enforcing in the VM, and systemd may only swapon files with this label.
sudo chcon -t swapfile_t "$file"
sudo tee "$unit_file" >/dev/null <<UNIT
[Unit]
Description=Swap file for podman-sandbox

[Swap]
What=$file

[Install]
WantedBy=swap.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable --now "$unit"
}
main "$@"
REMOTE
fi

if [ "$RESTART" = true ]; then
    podman machine stop
    # From here a failure would leave the VM, and every sandbox, down: say how to recover.
    if ! podman machine set --memory "$TARGET_MEMORY" || ! podman machine start; then
        echo >&2
        echo "Changing memory to $TARGET_MEMORY MiB failed, and the VM may be stopped." >&2
        echo "Start it again with: podman machine start" >&2
        echo "Then check the memory with: podman-sandbox-machine status" >&2
        exit 1
    fi
fi

echo
podman machine ssh 'free -m'
if [ "$RESTART" = true ]; then
    echo
    echo "Reattach to any sandbox the restart stopped with: podman-sandbox-start --continue"
fi
