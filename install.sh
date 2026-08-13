#!/usr/bin/env bash
#
# ili9481 DRM driver — install / uninstall
#
# Registers the out-of-tree kernel module with DKMS so it survives kernel
# upgrades, then compiles and installs the device tree overlay.
#
# Usage:
#   sudo ./install.sh               install driver + overlay
#   sudo ./install.sh --no-overlay  install driver only
#   sudo ./install.sh --uninstall   remove both
#   sudo ./install.sh --help
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${LOG_FILE:-/tmp/ili9481-$(date +%Y%m%d-%H%M%S).log}"
ACTION="install"
SKIP_OVERLAY=0
KVER="$(uname -r)"

# --------------------------------------------------------------------------
# Logging
# --------------------------------------------------------------------------

if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'; C_BLUE=$'\033[36m'
else
    C_RESET=''; C_BOLD=''; C_DIM=''
    C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''
fi

STEP_NO=0
TOTAL_STEPS=6

_logfile() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >>"$LOG_FILE"; }

banner() {
    printf '\n%s%s%s\n' "$C_BOLD" "$1" "$C_RESET"
    printf '%s%s%s\n' "$C_DIM" "$(printf '%.0s-' $(seq 1 ${#1}))" "$C_RESET"
    _logfile "### $1"
}

step() {
    STEP_NO=$((STEP_NO + 1))
    printf '\n%s[%d/%d]%s %s%s%s\n' \
        "$C_BLUE" "$STEP_NO" "$TOTAL_STEPS" "$C_RESET" "$C_BOLD" "$1" "$C_RESET"
    _logfile "=== [$STEP_NO/$TOTAL_STEPS] $1"
}

info() { printf '       %s\n' "$1"; _logfile "INFO  $1"; }
ok()   { printf '       %s+%s %s\n' "$C_GREEN" "$C_RESET" "$1"; _logfile "OK    $1"; }
warn() { printf '       %s!%s %s\n' "$C_YELLOW" "$C_RESET" "$1"; _logfile "WARN  $1"; }
skip() { printf '       %s-%s %s\n' "$C_DIM" "$C_RESET" "$1"; _logfile "SKIP  $1"; }

die() {
    printf '\n%sFAILED:%s %s\n' "$C_RED" "$C_RESET" "$1" >&2
    printf '%sFull output: %s%s\n\n' "$C_DIM" "$LOG_FILE" "$C_RESET" >&2
    _logfile "FATAL $1"
    exit 1
}

# Run a command quietly; full output goes to the log, failures abort.
run() {
    _logfile "RUN   $*"
    if ! "$@" >>"$LOG_FILE" 2>&1; then
        die "Command failed: $*"
    fi
}

# Run a command, tolerate failure, return its status.
try() {
    _logfile "TRY   $*"
    "$@" >>"$LOG_FILE" 2>&1 || return $?
}

# --------------------------------------------------------------------------
# Arguments
# --------------------------------------------------------------------------

usage() {
    sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --uninstall)   ACTION="uninstall" ;;
        --no-overlay)  SKIP_OVERLAY=1 ;;
        -h|--help)     usage ;;
        *)             printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
    shift
done

# Re-exec under sudo if needed so the user can just run ./install.sh
if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -E "${BASH_SOURCE[0]}" "$@"
    fi
    die "This script must run as root (install sudo, or run as root)."
fi

: >"$LOG_FILE"
chmod 0644 "$LOG_FILE"

# --------------------------------------------------------------------------
# Package metadata (read from dkms.conf so there is one source of truth)
# --------------------------------------------------------------------------

[[ -f "$SCRIPT_DIR/dkms.conf" ]] || die "dkms.conf not found in $SCRIPT_DIR"

PKG_NAME="$(sed -n 's/^PACKAGE_NAME="\(.*\)"$/\1/p' "$SCRIPT_DIR/dkms.conf")"
PKG_VER="$(sed -n 's/^PACKAGE_VERSION="\(.*\)"$/\1/p' "$SCRIPT_DIR/dkms.conf")"

[[ -n "$PKG_NAME" && -n "$PKG_VER" ]] \
    || die "Could not parse PACKAGE_NAME/PACKAGE_VERSION from dkms.conf"

SRC_DIR="/usr/src/${PKG_NAME}-${PKG_VER}"
OVERLAY_DTS="$SCRIPT_DIR/${PKG_NAME}-overlay.dts"
BUILD_DIR="$SCRIPT_DIR/build"

# Bookworm moved the boot partition; support both layouts.
if [[ -d /boot/firmware/overlays ]]; then
    OVERLAY_DIR="/boot/firmware/overlays"
    CONFIG_TXT="/boot/firmware/config.txt"
elif [[ -d /boot/overlays ]]; then
    OVERLAY_DIR="/boot/overlays"
    CONFIG_TXT="/boot/config.txt"
else
    OVERLAY_DIR=""
    CONFIG_TXT=""
fi

# ==========================================================================
# Uninstall
# ==========================================================================

do_uninstall() {
    TOTAL_STEPS=3
    banner "Removing ${PKG_NAME} ${PKG_VER}"
    info "Log: $LOG_FILE"

    step "Unloading module"
    if lsmod | grep -q "^${PKG_NAME}\b"; then
        if try modprobe -r "$PKG_NAME"; then
            ok "Module unloaded"
        else
            warn "Could not unload (in use?) — removal continues, reboot to finish"
        fi
    else
        skip "Not currently loaded"
    fi

    step "Removing from DKMS"
    if dkms status -m "$PKG_NAME" 2>/dev/null | grep -q "$PKG_NAME"; then
        run dkms remove -m "$PKG_NAME" -v "$PKG_VER" --all
        ok "Unregistered from DKMS"
    else
        skip "Not registered with DKMS"
    fi

    if [[ -d "$SRC_DIR" ]]; then
        run rm -rf "$SRC_DIR"
        ok "Removed $SRC_DIR"
    fi
    run depmod -a

    step "Removing overlay"
    if [[ -n "$OVERLAY_DIR" && -f "$OVERLAY_DIR/${PKG_NAME}.dtbo" ]]; then
        run rm -f "$OVERLAY_DIR/${PKG_NAME}.dtbo"
        ok "Removed $OVERLAY_DIR/${PKG_NAME}.dtbo"
        warn "Remove the 'dtoverlay=${PKG_NAME}' line from $CONFIG_TXT by hand"
    else
        skip "No overlay installed"
    fi

    printf '\n%sUninstalled.%s Reboot to fully release the display.\n\n' \
        "$C_GREEN" "$C_RESET"
}

# ==========================================================================
# Install
# ==========================================================================

do_install() {
    banner "Installing ${PKG_NAME} ${PKG_VER}"
    info "Kernel: $KVER"
    info "Log:    $LOG_FILE"

    # ---- 1. Preflight -----------------------------------------------------
    step "Checking prerequisites"

    local missing=()
    for f in "${PKG_NAME}.c" Makefile dkms.conf; do
        [[ -f "$SCRIPT_DIR/$f" ]] || missing+=("$f")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        die "Missing required file(s) in $SCRIPT_DIR: ${missing[*]}"
    fi
    ok "Source files present"

    if [[ $SKIP_OVERLAY -eq 0 ]]; then
        if [[ ! -f "$OVERLAY_DTS" ]]; then
            warn "$(basename "$OVERLAY_DTS") not found — skipping overlay"
            SKIP_OVERLAY=1
        elif [[ -z "$OVERLAY_DIR" ]]; then
            warn "No /boot overlays directory found — skipping overlay"
            SKIP_OVERLAY=1
        else
            ok "Overlay source present ($OVERLAY_DIR)"
        fi
    fi

    if [[ -e /sys/firmware/devicetree/base/model ]]; then
        info "Board: $(tr -d '\0' </sys/firmware/devicetree/base/model)"
    fi

    # ---- 2. Dependencies --------------------------------------------------
    step "Installing build dependencies"

    local pkgs=()
    command -v dkms >/dev/null 2>&1 || pkgs+=(dkms)
    command -v make >/dev/null 2>&1 || pkgs+=(build-essential)
    if [[ $SKIP_OVERLAY -eq 0 ]]; then
        command -v dtc >/dev/null 2>&1 || pkgs+=(device-tree-compiler)
    fi
    [[ -d "/lib/modules/$KVER/build" ]] || pkgs+=("linux-headers-$KVER")

    if [[ ${#pkgs[@]} -gt 0 ]]; then
        info "Need: ${pkgs[*]}"
        info "Refreshing package lists (this may take a moment)..."
        run apt-get update
        for p in "${pkgs[@]}"; do
            info "Installing $p ..."
            run apt-get install -y "$p"
        done
        ok "Dependencies installed"
    else
        skip "All dependencies already present"
    fi

    [[ -d "/lib/modules/$KVER/build" ]] \
        || die "Kernel headers for $KVER still missing. Try: apt install raspberrypi-kernel-headers"
    ok "Kernel headers found at /lib/modules/$KVER/build"

    # ---- 3. Clear previous installs --------------------------------------
    step "Clearing previous installations"

    if lsmod | grep -q "^${PKG_NAME}\b"; then
        if try modprobe -r "$PKG_NAME"; then
            ok "Unloaded running module"
        else
            warn "Module in use and could not be unloaded — reboot after install"
        fi
    else
        skip "Module not currently loaded"
    fi

    # Hand-copied .ko files make DKMS refuse to install ("already installed
    # unversioned"). Remove any that are not DKMS-managed.
    local stale
    stale="$(find "/lib/modules/$KVER" -name "${PKG_NAME}.ko*" \
                 -not -path '*/updates/dkms/*' 2>/dev/null || true)"
    if [[ -n "$stale" ]]; then
        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            run rm -f "$f"
            ok "Removed stale module: $f"
        done <<<"$stale"
        run depmod -a
    else
        skip "No stale unversioned modules"
    fi

    if dkms status -m "$PKG_NAME" 2>/dev/null | grep -q "$PKG_NAME"; then
        info "Existing DKMS registration found — removing it first"
        try dkms remove -m "$PKG_NAME" -v "$PKG_VER" --all || true
        ok "Previous DKMS entry cleared"
    else
        skip "No existing DKMS registration"
    fi

    # ---- 4. DKMS ----------------------------------------------------------
    step "Registering with DKMS"

    run rm -rf "$SRC_DIR"
    run mkdir -p "$SRC_DIR"
    run cp "$SCRIPT_DIR/${PKG_NAME}.c" "$SCRIPT_DIR/Makefile" \
           "$SCRIPT_DIR/dkms.conf" "$SRC_DIR/"
    ok "Staged source to $SRC_DIR"

    info "dkms add ..."
    run dkms add -m "$PKG_NAME" -v "$PKG_VER"
    ok "Added"

    info "dkms build ... (compiling against $KVER, please wait)"
    run dkms build -m "$PKG_NAME" -v "$PKG_VER"
    ok "Built"

    info "dkms install ..."
    run dkms install -m "$PKG_NAME" -v "$PKG_VER"
    ok "Installed"

    # ---- 5. Overlay -------------------------------------------------------
    step "Building device tree overlay"

    if [[ $SKIP_OVERLAY -eq 1 ]]; then
        skip "Overlay step skipped"
    else
        run mkdir -p "$BUILD_DIR"
        info "Compiling $(basename "$OVERLAY_DTS") ..."
        run dtc -@ -I dts -O dtb -o "$BUILD_DIR/${PKG_NAME}.dtbo" "$OVERLAY_DTS"
        ok "Compiled ${PKG_NAME}.dtbo"

        if [[ -f "$OVERLAY_DIR/${PKG_NAME}.dtbo" ]]; then
            run cp "$OVERLAY_DIR/${PKG_NAME}.dtbo" \
                   "$OVERLAY_DIR/${PKG_NAME}.dtbo.bak"
            info "Backed up previous overlay to ${PKG_NAME}.dtbo.bak"
        fi

        run cp "$BUILD_DIR/${PKG_NAME}.dtbo" "$OVERLAY_DIR/"
        ok "Installed to $OVERLAY_DIR/${PKG_NAME}.dtbo"

        if grep -qE "^\s*dtoverlay=${PKG_NAME}\b" "$CONFIG_TXT" 2>/dev/null; then
            ok "config.txt already loads the overlay"
        else
            warn "$CONFIG_TXT does not load the overlay yet. Add:"
            printf '\n           %sdtoverlay=%s%s\n\n' \
                "$C_BOLD" "$PKG_NAME" "$C_RESET"
        fi

        if ! grep -qE "^\s*dtparam=spi=on" "$CONFIG_TXT" 2>/dev/null; then
            warn "SPI may not be enabled. Consider adding: dtparam=spi=on"
        fi
    fi

    # ---- 6. Verify --------------------------------------------------------
    step "Verifying"

    run depmod -a

    local status
    status="$(dkms status -m "$PKG_NAME" 2>/dev/null || true)"
    if [[ -n "$status" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && ok "dkms: $line"
        done <<<"$status"
    else
        warn "dkms status returned nothing"
    fi

    local kofile
    kofile="$(modinfo -n "$PKG_NAME" 2>/dev/null || true)"
    if [[ -n "$kofile" ]]; then
        ok "Module resolves to: $kofile"
    else
        warn "modinfo could not resolve the module"
    fi

    info "Loading module ..."
    if try modprobe "$PKG_NAME"; then
        ok "Module loaded"
    else
        warn "modprobe failed — usually fine before a reboot if the overlay is new"
    fi

    if dmesg 2>/dev/null | grep -qi "$PKG_NAME"; then
        info "Recent kernel messages:"
        dmesg | grep -i "$PKG_NAME" | tail -n 5 | sed 's/^/         /'
    fi

    printf '\n%sDone.%s DKMS will now rebuild this module on every kernel upgrade.\n' \
        "$C_GREEN" "$C_RESET"
    printf 'Reboot to bring the display up cleanly, then check:\n'
    printf '  %sdmesg | grep -i %s%s\n'  "$C_DIM" "$PKG_NAME" "$C_RESET"
    printf '  %sfbset -i%s\n\n'          "$C_DIM" "$C_RESET"
    printf 'Log saved to %s\n\n' "$LOG_FILE"
}

# ==========================================================================

case "$ACTION" in
    install)   do_install ;;
    uninstall) do_uninstall ;;
esac
