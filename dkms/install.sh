#!/usr/bin/env bash
#
# Build the patched NVIDIA 620.85.02 open kernel modules through DKMS and
# install them for the running kernel.
#
# Usage:
#   sudo ./dkms/install.sh                       # running kernel
#   sudo ./dkms/install.sh --kernel 7.3.7-2-cachyos-bore-lto
#                                                # kernel installed but not booted
#
# The source tree staged in /usr/src is a snapshot of this repository; keep
# the repository around and re-run this script after rebasing the patches on
# a new driver release.
#
set -euo pipefail

PKG="nvidia-va"
VER="620.85.02"
SRC="/usr/src/${PKG}-${VER}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Target kernel: --kernel <uname -r> wins, then $KVER, then the running kernel.
# Needed right after a kernel upgrade, when the running kernel's build tree is
# already gone but the new one is installed.
TARGET_KERNEL="${KVER:-}"
while [ $# -gt 0 ]; do
    case "$1" in
        -k|--kernel)
            TARGET_KERNEL="$2"
            shift 2
            ;;
        --kernel=*)
            TARGET_KERNEL="${1#*=}"
            shift
            ;;
        -h|--help)
            echo "usage: sudo $0 [--kernel <uname -r>]"
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            exit 1
            ;;
    esac
done
KVER="${TARGET_KERNEL:-$(uname -r)}"

if [ "$(id -u)" -ne 0 ]; then
    exec sudo KVER="$KVER" -- "$0"
fi

if [ ! -d "/lib/modules/${KVER}/build" ]; then
    echo "error: kernel build tree for ${KVER} is missing (install the headers)" >&2
    exit 1
fi

if [ ! -f "$REPO_DIR/dkms/dkms.conf" ]; then
    echo "error: ${REPO_DIR} does not look like the NVIDIA source tree" >&2
    exit 1
fi

echo "== staging ${REPO_DIR} in ${SRC}"
rm -rf "$SRC"
mkdir -p "$SRC"
# Stage tracked files only: build artifacts and .git would otherwise bloat the
# DKMS source snapshot by hundreds of MB and copy stale objects.
if git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$REPO_DIR" archive --format=tar HEAD | tar -x -C "$SRC"
else
    cp -a --reflink=auto "$REPO_DIR"/. "$SRC"/
    rm -rf "$SRC/.git"
fi
install -m 0644 "$REPO_DIR/dkms/dkms.conf" "$SRC/dkms.conf"

echo "== removing previous ${PKG}/${VER} registrations"
dkms remove -m "$PKG" -v "$VER" --all >/dev/null 2>&1 || true

echo "== dkms add"
dkms add -m "$PKG" -v "$VER"

echo "== dkms build for ${KVER} (this takes a while)"
dkms build -m "$PKG" -v "$VER" -k "$KVER" --force

echo "== dkms install"
dkms install -m "$PKG" -v "$VER" -k "$KVER" --force

echo "== update module dependencies"
depmod -a "$KVER"

echo "== rebuild initramfs"
if command -v limine-mkinitcpio >/dev/null 2>&1; then
    limine-mkinitcpio
elif compgen -G "/etc/mkinitcpio.d/*.preset" >/dev/null; then
    mkinitcpio -P
else
    echo "warning: no mkinitcpio presets found; rebuild the initramfs manually" >&2
fi

echo
echo "installed module: $(modinfo -n nvidia)"
echo "marker count:     $(strings "$(modinfo -n nvidia)" | grep -c 'keeping VA block')"
echo
echo "reboot, then:"
echo "  journalctl -k -b | grep -E 'NVRM|nvidia-drm'"
echo "  modinfo nvidia | grep -E 'version|filename'"
