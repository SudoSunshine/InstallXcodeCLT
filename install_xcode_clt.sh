#!/bin/bash
#
# install_xcode_clt.sh
#
# Author:   Ellie Romero (https://github.com/SudoSunshine)
# Version:  1.5.0
# Updated:  2026-12-21
# Created:  2026-04-26
#
# Installs the Xcode Command Line Tools (CLT) on macOS. Does not install full Xcode.
# Runs as root from a Jamf Pro policy, or standalone in Terminal with sudo. No
# logged-in user is needed, so it is safe during Automated Device Enrollment.
#
# Never switches a working full-Xcode selection to CLT. CLT is verified on its own
# (DEVELOPER_DIR), so a Mac with Xcode selected keeps it. xcode-select is only
# pointed at CLT when the current selection is empty or has no usable clang.
#
# Run:      Jamf Pro policy (script payload), or: sudo ./install_xcode_clt.sh
# Requires: macOS, internet access to Apple's software update catalog, run as root
#
# Parameters (Jamf Pro script payload):
#   $4  Install Xcode CLT   true/false, default true (blank = true).
#                           Installs or verifies CLT.
#   $5  Force reinstall     true/false, default false.
#                           Reinstalls even if CLT verifies. The existing CLT is moved
#                           aside first and restored if the reinstall fails. Implies
#                           $4, so $5=true alone is enough.
#   Accepted values: true, false, yes, no, 1, 0.
#   $4 false and $5 false = nothing to do (exit 0).
#
# Exit codes:
#   0    CLT present and verified (installed now or already there), or nothing requested
#   1    Install failed, catalog lookup failed, bad parameter, or not root
#   129  HUP, 130 INT, 143 TERM (interrupted; previous CLT restored if forcing)
################################################################################

# ============================================================================
# 1. Settings
# ============================================================================
set -o pipefail

SCRIPT_NAME="install_xcode_clt.sh"
SCRIPT_VERSION="1.5.0"

# Seconds to wait after install before verifying xcrun. Raise on slow
# hardware / VMs if verify races the tools-path registration.
CLT_VERIFY_SLEEP=2

CLT_PATH="/Library/Developer/CommandLineTools"
# Where force reinstall parks the existing CLT until the new one verifies.
CLT_BACKUP_PATH="/Library/Developer/CommandLineTools.install_xcode_clt-backup"
# softwareupdate reads this flag file to surface the CLT package.
CLT_FLAG_FILE="/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
# Receipt package id for the CLT executables, per Apple's "Installing
# the command-line tools" doc. Read via pkgutil for audit logging.
CLT_RECEIPT_ID="com.apple.pkg.CLTools_Executables"

CLEANUP_DONE=false
CLT_BACKUP_MADE=false

PARAM_INSTALL_CLT="${4}"
PARAM_FORCE_REINSTALL="${5}"

# ============================================================================
# 2. Helpers
# ============================================================================
# 2.1 log: print a message with the script name in front. Args: message.
log() {
    echo "[${SCRIPT_NAME}] $1"
}

# 2.2 cleanup: restore the previous CLT if a force reinstall did not finish. Runs on every exit.
# Also removes the softwareupdate flag file. The guard stops a second run.
# Set up as the EXIT trap below. shellcheck flags it as unreachable, so its directive is kept.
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

# 2.3 fail: log the failure lines and exit 1. The cleanup trap still runs on exit.
# Args: one or more message lines.
fail() {
    local line
    for line in "$@"; do
        log "$line"
    done
    log "RESULT: FAILED. Xcode CLT is not installed/verified."
    exit 1
}

# 2.4 parse_bool_param: turn a Jamf boolean parameter into true or false on stdout. Blank returns
#     the default.
# Args: value, parameter name, default. Unrecognized input logs to stderr and returns 1
# (not exit): it is called inside $(...), so the caller adds '|| fail'.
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

# 2.5 verify_clt: return 0 if the CLT works. Read-only. Checks the folder, then runs clang from the
#     CLT.
# Uses DEVELOPER_DIR, so the result does not depend on xcode-select.
verify_clt() {
    [[ -d "$CLT_PATH" ]] || return 1
    DEVELOPER_DIR="$CLT_PATH" xcrun --no-cache clang --version &>/dev/null
}

# 2.6 active_dir_usable: return 0 if the currently selected developer directory resolves a clang.
# Does not run clang: a full Xcode's clang can stop on an unaccepted licence as root.
active_dir_usable() {
    local clang
    clang=$(env -u DEVELOPER_DIR xcrun --no-cache --find clang 2>/dev/null) || return 1
    [[ -n "$clang" && -x "$clang" ]]
}

# 2.7 ensure_active_dir: keep a working developer directory selected. Switches to CLT only if
#     nothing usable is selected.
# Returns 1 if the switch fails.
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

# 2.8 log_clt_version: log the installed CLT version from its pkgutil receipt. Informational only;
#     never fails.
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

# 2.9 move_clt_aside: move the existing CLT aside for a force reinstall, so a reinstall that does
#     nothing fails verification.
# cleanup restores it unless the new CLT verifies. Exits the run if the move fails.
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

# 2.10 discard_clt_backup: delete the backup of the previous CLT once the new one has verified.
discard_clt_backup() {
    [[ "$CLT_BACKUP_MADE" == "true" ]] || return 0
    CLT_BACKUP_MADE=false
    rm -rf "$CLT_BACKUP_PATH"
    log "Removed the previous CLT backup."
}

# 2.11 install_clt: install the CLT with softwareupdate, without user interaction. Exits 1 if no CLT
#     package is listed.
# Picks the newest stable package from the catalog and uses a beta only if nothing else is listed.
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

# ============================================================================
# 3. Main
# ============================================================================
# 3.1 main: run the install, verify and select steps in order, then exit with the result.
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
