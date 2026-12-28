#!/bin/bash
# scripts/cleanup_after_removal.sh
# Standalone post-removal cleanup: simulates 'apt-get autoremove --purge',
# shows exactly what would be removed, asks for confirmation, and only then
# runs it, followed by 'apt-get autoclean'.
#
# debloat.sh runs the same code (run_cleanup in scripts/functions.sh) at the
# end of a debloat; this wrapper exists so the cleanup can also be run on
# its own. Packages removed here are appended to the removal record when one
# exists, so revert_debloat.sh can still undo them.

set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"

if [[ ! -f "${SCRIPT_DIR}/functions.sh" ]]; then
    echo "[ERROR] ${SCRIPT_DIR}/functions.sh not found; this script needs the full ubuntu-debloater tree." >&2
    exit 1
fi
# shellcheck source=functions.sh
source "${SCRIPT_DIR}/functions.sh"

command_exists apt-get || log_error "apt-get not found. This script requires APT."

RECORD_FILE=""
if FOUND_RECORD="$(find_removal_record)"; then
    RECORD_FILE="$FOUND_RECORD"
    log_info "Removal record: ${RECORD_FILE} (autoremoved packages will be appended to it)"
fi

run_cleanup "$RECORD_FILE" ""
log_info "Cleanup operations finished."
