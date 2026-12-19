#!/bin/bash
# ============================================================
# install_xcode_clt.sh
# Version: 1.5.0
#
# Installs the Xcode Command Line Tools (CLT) on macOS via
# Jamf Pro. Does NOT install full Xcode. Runs as root from a
# Jamf Pro policy, or standalone in Terminal with sudo. No
# logged-in user required, so it is safe during Automated
# Device Enrollment.
#
# Never switches a working full-Xcode selection to CLT. CLT is
# verified on its own (DEVELOPER_DIR), so a Mac with Xcode
# selected keeps it; xcode-select is only pointed at CLT when
# the current selection is empty or has no usable clang.
#
# JAMF PRO PARAMETERS
#   $4  Install Xcode CLT  (true/false, default true)
#         Install/verify CLT. Blank = true.
#   $5  Force reinstall    (true/false, default false)
#         Reinstall even if CLT already verifies. The existing CLT
#         is moved aside first and restored if the reinstall fails.
#         Implies Install, so $5=true alone is enough (no need to set $4).
#   Accepted values: true, false, yes, no, 1, 0.
#   Install false + Force false = nothing to do (exit 0).
#
# EXIT CODES
#   0    CLT present and verified (installed now or already there), or
#        nothing requested ($4 false, $5 false)
#   1    Install failed, catalog lookup failed, bad parameter, or not root
#   129  HUP, 130 INT, 143 TERM (interrupted; previous CLT restored if forcing)
#
# Author:  SudoSunshine (https://github.com/SudoSunshine)
# Created: 2026-04-26
#
# CHANGELOG (condensed; full detail in version control)
#   1.5.0  Verification is read-only: CLT is tested with
#          DEVELOPER_DIR="$CLT_PATH" and clang must execute, so a
#          selected full Xcode is no longer switched to CLT and can no
#          longer satisfy the check. xcode-select is switched only when
#          the selection is unusable, and a failed switch now fails.
#          Signal traps exit (129/130/143) instead of resuming.
#          Force reinstall moves the old CLT aside (restored on failure)
#          instead of xcode-select --reset, so a no-op install fails.
#          Root check. RESULT lines on every exit. softwareupdate -l
#          output logged when no label is found. Stable labels
#          preferred over beta. Parameter trim no longer uses xargs.
#          MIGRATION (from 1.3.x and earlier): $4=false used to mean
#          "install if missing, don't force"; it now means do nothing.
#   1.4.0  PARAMETER LAYOUT CHANGED. Added $4 Install (default true) and
#          moved Force reinstall to $5 (was $4). Force now implies
#          Install, so $5=true alone forces a reinstall. Re-map any
#          existing policy that set $4=true to force.
#   1.3.0  Fixed CLT label extraction on macOS 26 (POSIX [[:space:]],
#          strips optional "Label:"). parse_bool_param returns instead
#          of exiting in a subshell. Hoisted CLT_VERIFY_SLEEP.
#   1.2.0  Added log_clt_version (reads the pkgutil CLT receipt).
#   1.1.0  Cleanup trap for the softwareupdate flag file; central fail().
#   1.0.0  Extracted CLT logic into a standalone policy; added force.
# ============================================================

set -o pipefail

# ------------------------------------------------------------
# SCRIPT IDENTITY
# ------------------------------------------------------------
SCRIPT_NAME="install_xcode_clt.sh"
SCRIPT_VERSION="1.5.0"

# ------------------------------------------------------------
# CONFIGURABLE VALUES  (safe to edit if your setup differs)
# ------------------------------------------------------------
# Seconds to wait after install before verifying xcrun. Raise on slow
# hardware / VMs if verify races the tools-path registration.
CLT_VERIFY_SLEEP=2

# ------------------------------------------------------------
# SYSTEM PATHS / CONSTANTS  (fixed by macOS / Apple; change with care)
# ------------------------------------------------------------
CLT_PATH="/Library/Developer/CommandLineTools"
# Where force reinstall parks the existing CLT until the new one verifies.
CLT_BACKUP_PATH="/Library/Developer/CommandLineTools.install_xcode_clt-backup"
# softwareupdate reads this flag file to surface the CLT package.
CLT_FLAG_FILE="/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
# Receipt package id for the CLT executables, per Apple's "Installing
# the command-line tools" doc. Read via pkgutil for audit logging.
CLT_RECEIPT_ID="com.apple.pkg.CLTools_Executables"

# ------------------------------------------------------------
# RUNTIME STATE  (set during execution; do not edit)
# ------------------------------------------------------------
CLEANUP_DONE=false
CLT_BACKUP_MADE=false

# ------------------------------------------------------------
# JAMF PRO PARAMETERS
# ------------------------------------------------------------
PARAM_INSTALL_CLT="${4}"
PARAM_FORCE_REINSTALL="${5}"

# ------------------------------------------------------------
# 1. Logging helper
# ------------------------------------------------------------
log() {
    echo "[${SCRIPT_NAME}] $1"
}

# ------------------------------------------------------------
# 1a. Cleanup (wired to the EXIT trap below)
#     Removes the softwareupdate on-demand flag file on any exit path,
#     and puts back the CLT that force reinstall moved aside if the run
#     ends before the new CLT verified. Guard prevents a double run.
# ------------------------------------------------------------
# cleanup is invoked via the trap, so shellcheck flags it as unreachable.
# SC2317 on 0.9.0/0.10.0, SC2329 on 0.11.0+. Disable both.
# shellcheck disable=SC2317,SC2329
cleanup() {
    [[ "$CLEANUP_DONE" == "true" ]] && return
    CLEANUP_DONE=true
    rm -f "$CLT_FLAG_FILE"

    if [[ "$CLT_BACKUP_MADE" == "true" ]]; then
        log "Reinstall did not complete. Restoring the previous CLT..."
        rm -rf "$CLT_PATH"
        if mv "$CLT_BACKUP_PATH" "$CLT_PATH"; then
            log "Previous CLT restored to $CLT_PATH."
        else
            log "WARNING: Restore failed. Previous CLT left at $CLT_BACKUP_PATH."
        fi
    fi
}
# EXIT does the cleanup. The signal traps only set the exit code: a trap
# replaces the default "die on signal", so without the exit the script
# would resume after the interrupted command and could report SUCCESS.
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# ------------------------------------------------------------
# 1b. Fail: log a final failure line(s) and exit 1. The cleanup trap
#     still runs on exit. Usage: fail "line 1" ["line 2" ...]
# ------------------------------------------------------------
fail() {
    local line
    for line in "$@"; do
        log "$line"
    done
    log "RESULT: FAILED. Xcode CLT is not installed/verified."
    exit 1
}

# ------------------------------------------------------------
# 2. Parse a Jamf boolean parameter -> "true"/"false" on stdout.
#    Blank returns the default. Unrecognized input logs to STDERR and
#    returns 1 (NOT exit): called as $(...), so an exit would only kill
#    the subshell. Caller appends '|| fail ...'.
# ------------------------------------------------------------
parse_bool_param() {
    local raw="$1"
    local name="$2"
    local default="${3:-false}"

    # Trim leading/trailing whitespace with parameter expansion, not
    # xargs: xargs strips quotes, eats backslashes and fails on an
    # unmatched quote (returning blank, i.e. silently the default).
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"

    if [[ -z "$raw" ]]; then
        echo "$default"
        return 0
    fi

    local value
    # printf, not echo: echo treats a value like "-n" as an option.
    value=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')    # bash 3.2 safe

    case "$value" in
        true|yes|1)  echo "true" ;;
        false|no|0)  echo "false" ;;
        *)
            log "ERROR: Unrecognized value for $name: '$raw'" >&2
            log "       Accepted values: true, false, yes, no, 1, 0 (blank = $default)" >&2
            return 1
            ;;
    esac
}

# ------------------------------------------------------------
# 3. Verify the CLT itself. Read-only: changes nothing on the Mac.
#    DEVELOPER_DIR points xcrun at the CLT for this one call, so the
#    check passes or fails on the CLT whatever xcode-select has
#    selected, and clang must actually execute (a resolvable path is
#    not enough after a macOS upgrade breaks the toolchain).
# ------------------------------------------------------------
verify_clt() {
    [[ -d "$CLT_PATH" ]] || return 1
    DEVELOPER_DIR="$CLT_PATH" xcrun --no-cache clang --version &>/dev/null
}

# ------------------------------------------------------------
# 3a. Is the active developer dir usable? Resolves clang through the
#     current selection without executing it: running a full Xcode's
#     clang as root can stop on an unaccepted Xcode licence, which
#     would wrongly mark a working Xcode as broken.
# ------------------------------------------------------------
active_dir_usable() {
    local clang
    clang=$(env -u DEVELOPER_DIR xcrun --no-cache --find clang 2>/dev/null) || return 1
    [[ -n "$clang" && -x "$clang" ]]
}

# ------------------------------------------------------------
# 3b. Make sure something usable is selected. Keeps a working
#     selection (full Xcode or CLT) and only switches to CLT when
#     nothing usable is selected. Returns 1 if that switch fails.
# ------------------------------------------------------------
ensure_active_dir() {
    local active
    active=$(xcode-select -p 2>/dev/null)

    if active_dir_usable; then
        if [[ "$active" == "$CLT_PATH"* ]]; then
            log "Active developer dir: $active"
        else
            log "Active developer dir is '${active:-default search}' and working. Leaving it selected."
        fi
        return 0
    fi

    log "Active developer dir '${active:-none}' has no usable clang. Switching to CLT..."
    xcode-select --switch "$CLT_PATH" || return 1
    active_dir_usable || return 1
    log "Active developer dir: $(xcode-select -p 2>/dev/null)"
}

# ------------------------------------------------------------
# 3c. Log the installed CLT package version from the pkgutil receipt.
#     Informational only; never fails the run.
# ------------------------------------------------------------
log_clt_version() {
    local version
    version=$(pkgutil --pkg-info="$CLT_RECEIPT_ID" 2>/dev/null \
        | awk '/^version:/ { print $2 }')

    if [[ -n "$version" ]]; then
        log "Installed CLT package version: $version (receipt $CLT_RECEIPT_ID)"
    else
        log "CLT package version: unknown (no $CLT_RECEIPT_ID receipt found)."
        log "  CLT may still be functional; version receipt is informational only."
    fi
}

# ------------------------------------------------------------
# 3d. Force reinstall: move the existing CLT aside so softwareupdate
#     sees it as missing, and so an install that does nothing fails
#     verification instead of passing on the old copy. cleanup()
#     restores it unless the new CLT verifies. Only clears an old
#     backup when a live CLT exists, so one copy is always kept.
# ------------------------------------------------------------
move_clt_aside() {
    if [[ ! -d "$CLT_PATH" ]]; then
        log "No existing CLT at $CLT_PATH to move aside."
        return 0
    fi

    rm -rf "$CLT_BACKUP_PATH"
    log "Moving existing CLT aside to $CLT_BACKUP_PATH (restored if the reinstall fails)..."
    mv "$CLT_PATH" "$CLT_BACKUP_PATH" \
        || fail "ERROR: Could not move $CLT_PATH aside."
    CLT_BACKUP_MADE=true
}

discard_clt_backup() {
    [[ "$CLT_BACKUP_MADE" == "true" ]] || return 0
    CLT_BACKUP_MADE=false
    rm -rf "$CLT_BACKUP_PATH"
    log "Removed the previous CLT backup."
}

# ------------------------------------------------------------
# 4. Install the CLT via softwareupdate (headless path for Jamf; the
#    interactive xcode-select --install is not used). Extracts the
#    package label from the softwareupdate catalog (both the macOS 26
#    "Label:" form and the older asterisk form) and picks the highest
#    stable release, falling back to a beta only if nothing else is
#    listed.
# ------------------------------------------------------------
install_clt() {
    log "Triggering silent CLT install via softwareupdate..."

    # The flag file tells softwareupdate to surface the CLT package.
    # Removal is handled inline below and by the cleanup trap.
    touch "$CLT_FLAG_FILE"

    # Extract the CLT label to feed softwareupdate -i.
    #   1. keep only the asterisk entry lines (excludes the Title: line)
    #   2. strip the leading "* "
    #   3. strip an optional leading "Label: "
    # Uses [[:space:]], NOT \s: sed -E on macOS does not honor \s (BSD
    # grep does), so POSIX classes keep both stages consistent.
    local catalog labels clt_label
    catalog=$(softwareupdate -l 2>&1)
    labels=$(printf '%s\n' "$catalog" \
        | grep -E '^[[:space:]]*\*.*Command Line Tools' \
        | sed -E -e 's/^[[:space:]]*\*[[:space:]]*//' -e 's/^Label:[[:space:]]*//')

    clt_label=$(printf '%s\n' "$labels" | grep -vi 'beta' | sort -V | tail -1)
    if [[ -z "$clt_label" ]]; then
        clt_label=$(printf '%s\n' "$labels" | grep -v '^$' | sort -V | tail -1)
    fi

    if [[ -z "$clt_label" ]]; then
        log "softwareupdate -l output (last lines):"
        printf '%s\n' "$catalog" | tail -5 \
            | while IFS= read -r line; do log "  [softwareupdate] $line"; done
        fail "ERROR: Could not find Xcode CLT in the softwareupdate catalog." \
             "       See the softwareupdate output above: the device may lack" \
             "       internet access, or the catalog may not list CLT for" \
             "       this macOS version."
    fi

    log "Found CLT package: $clt_label"
    log "Installing. This may take a few minutes..."

    # pipefail (set at top) lets this if! catch a failed install.
    if ! softwareupdate -i "$clt_label" --agree-to-license 2>&1 \
        | while IFS= read -r line; do log "  [softwareupdate] $line"; done; then
        fail "ERROR: softwareupdate -i failed for '$clt_label'."
    fi

    rm -f "$CLT_FLAG_FILE"
    sleep "$CLT_VERIFY_SLEEP"
}

# ------------------------------------------------------------
# MAIN
# ------------------------------------------------------------
main() {
    log "Starting. Version $SCRIPT_VERSION"

    local do_install force_reinstall
    do_install=$(parse_bool_param     "$PARAM_INSTALL_CLT"       "\$4 (Install Xcode CLT)"  "true") \
        || fail "ERROR: Bad Jamf parameter \$4. See the message above."
    force_reinstall=$(parse_bool_param "$PARAM_FORCE_REINSTALL"  "\$5 (Force reinstall)"    "false") \
        || fail "ERROR: Bad Jamf parameter \$5. See the message above."

    log "Parameter summary:"
    log "  Install Xcode CLT: $do_install"
    log "  Force reinstall:   $force_reinstall"

    # Force reinstall implies Install: setting $5 alone is enough, no
    # need to also set $4.
    if [[ "$force_reinstall" == "true" && "$do_install" == "false" ]]; then
        log "Force reinstall is on; enabling Install (\$4) too."
        do_install=true
    fi

    # Nothing requested.
    if [[ "$do_install" == "false" ]]; then
        log "Install is false and Force reinstall is off. Nothing to do."
        log "  Note: before v1.4.0, \$4 was Force reinstall and \$4=false still"
        log "  installed a missing CLT. A policy built for that layout needs"
        log "  \$4 blank or true now."
        log "RESULT: SKIPPED (nothing requested)."
        exit 0
    fi

    if [[ $EUID -ne 0 ]]; then
        fail "ERROR: Must run as root (Jamf policy, or sudo in Terminal)."
    fi

    # Fast path: already healthy and not forcing.
    if [[ "$force_reinstall" == "false" ]]; then
        log "Checking for an existing Xcode CLT install..."
        if verify_clt; then
            log "Xcode CLT verified at $CLT_PATH. Nothing to install."
            ensure_active_dir \
                || fail "ERROR: CLT verified but no working developer dir could be selected." \
                        "       xcode-select -p: $(xcode-select -p 2>&1)"
            log_clt_version
            log "RESULT: SUCCESS (already present)."
            exit 0
        fi
        log "No working CLT found. Proceeding with install."
    else
        log "Force reinstall requested."
        move_clt_aside
    fi

    install_clt

    # Final verification: the same read-only check as the fast path,
    # then a usable selection.
    if [[ ! -d "$CLT_PATH" ]]; then
        fail "ERROR: softwareupdate finished but $CLT_PATH is missing." \
             "       The install may have done nothing (see its output above)."
    fi

    if ! verify_clt; then
        fail "ERROR: CLT installed but its clang does not execute." \
             "       xcode-select -p: $(xcode-select -p 2>&1)"
    fi

    ensure_active_dir \
        || fail "ERROR: CLT installed but no working developer dir could be selected." \
                "       xcode-select -p: $(xcode-select -p 2>&1)"

    discard_clt_backup
    log "Xcode CLT installed and verified at: $CLT_PATH"
    log_clt_version
    log "RESULT: SUCCESS."
    exit 0
}

main
