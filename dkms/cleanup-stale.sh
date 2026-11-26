#!/usr/bin/env bash
#
# Remove stale DKMS content left behind by older nvidia-va builds:
#   - nvidia-va versions older than the newest one (kernel modules + /usr/src snapshot)
#   - /usr/src snapshots whose version is no longer registered in DKMS
#   - /lib/modules/<kver> trees that no installed package owns any more
#   - DKMS per-kernel records for kernels that no longer exist
#
# Usage:
#   sudo ./dkms/cleanup-stale.sh          # print actions, then apply
#   DRY_RUN=1 sudo ./dkms/cleanup-stale.sh
#
set -euo pipefail

PKG="nvidia-va"
RUNNING="$(uname -r)"
DRY_RUN="${DRY_RUN:-0}"

if [ "$(id -u)" -ne 0 ]; then
    exec sudo -- "$0" "$@"
fi

run() {
    if [ "$DRY_RUN" = "1" ]; then
        echo "   [dry-run] $*"
    else
        eval "$@"
    fi
}

# --- 1) keep only the newest nvidia-va version --------------------------------
mapfile -t VERS < <(dkms status -m "$PKG" 2>/dev/null |
    sed -nE 's#^'"$PKG"'/([^,]+),.*#\1#p' | sort -uV)

if [ "${#VERS[@]}" -gt 1 ]; then
    KEEP="${VERS[$(( ${#VERS[@]} - 1 ))]}"
    for v in "${VERS[@]}"; do
        [ "$v" = "$KEEP" ] && continue
        echo "== stale DKMS version ${PKG}/${v} (keeping ${KEEP})"
        run "dkms remove -m '$PKG' -v '$v' --all >/dev/null 2>&1 || true"
        run "rm -rf '/var/lib/dkms/$PKG/$v'"
        run "rm -rf '/usr/src/$PKG-$v'"
    done
fi

# --- 2) orphaned /usr/src snapshots ------------------------------------------
for s in /usr/src/"$PKG"-*; do
    [ -d "$s" ] || continue
    v="${s##*/$PKG-}"
    if ! printf '%s\n' "${VERS[@]}" | grep -qx "$v"; then
        echo "== orphan source snapshot $s ($(du -sh "$s" | cut -f1))"
        run "rm -rf '$s'"
    fi
done

# --- 3) kernel module trees no package owns -----------------------------------
for d in /lib/modules/*/; do
    k="$(basename "$d")"
    [ "$k" = "$RUNNING" ] && continue
    if ! pacman -Qqo "$d" >/dev/null 2>&1; then
        echo "== orphan kernel tree /lib/modules/$k ($(du -sh "$d" 2>/dev/null | cut -f1))"
        run "rm -rf '/lib/modules/$k'"
    fi
done

# --- 4) DKMS records for kernels that no longer exist -------------------------
for kd in /var/lib/dkms/*/kernel-*-x86_64; do
    [ -e "$kd" ] || continue
    k="$(basename "$kd")"
    k="${k#kernel-}"
    k="${k%-x86_64}"
    if [ ! -d "/lib/modules/$k" ]; then
        echo "== stale DKMS record $kd"
        run "rm -rf '$kd'"
    fi
done

# --- 5) refresh -----------------------------------------------------------------
if [ "$DRY_RUN" != "1" ]; then
    echo "== depmod + initramfs"
    depmod -a
    if command -v limine-mkinitcpio >/dev/null 2>&1; then
        limine-mkinitcpio
    fi
fi

echo
echo "== ${PKG} left:"
dkms status -m "$PKG" || true
echo "== /usr/src left:"
ls -1d /usr/src/"$PKG"-* 2>/dev/null || echo "  (none)"
