#!/bin/bash
# Undula integration for tw93/Mole V1.78.0. No CLI options or cleanup commands.
set -euo pipefail
umask 077
[[ "$#" == 0 && "$EUID" != 0 && -d "$TMPDIR" && -O "$TMPDIR" && ! -L "$TMPDIR" ]] || exit 2
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C LANG=C
export MOLE_DRY_RUN=1 MO_NO_OPLOG=1 MOLE_LOG_ROTATED=1
export MOLE_PKG_RECEIPT_CACHE_FILE="$TMPDIR/receipts" MOLE_RESOLVED_TMPDIR="$TMPDIR"
undula_root="$(cd -P -- "${BASH_SOURCE[0]%/*}" && pwd)"
cd "$TMPDIR"
source "$undula_root/lib/core/base.sh"
undula_home="$HOME"
HOME="$TMPDIR"
source "$undula_root/lib/core/log.sh"
HOME="$undula_home"
source "$undula_root/bin/clean.sh"
[[ "$DRY_RUN" == true ]] || exit 3
CLEAN_PREVIEW_FINAL_FILE="$TMPDIR/preview.txt"
EXPORT_LIST_FILE="$CLEAN_PREVIEW_FINAL_FILE"
adopt_sudo_session() { return 1; }
has_sudo_session() { return 1; }
# Limit this integration to local caches, development tools and application logs.
# Avoid full disk permission probes, other apps' maintenance, and user documents.
publish_installed_apps_cache() { :; }
check_tcc_permissions() { :; }
start_legacy_analyzer_cache_sweep() { :; }
start_project_cache_prefetch() { :; }
clean_trash() { :; }
clean_finder_metadata() { :; }
_clean_incomplete_downloads() { :; }
_clean_mail_downloads() { :; }
_clean_recent_items() { :; }
run_cloud_and_office_cleanup() { :; }
clean_orphaned_app_data() { :; }
clean_orphaned_container_stubs() { :; }
clean_orphaned_system_services() { :; }
show_user_launch_agent_hint_notice() { :; }
clean_cached_device_firmware() { :; }
clean_time_machine_failed_backups() { :; }
check_large_file_candidates() { :; }
show_project_artifact_hint_notice() { :; }
# Use the upstream binary ledger, never parse terminal output or a path from a log.
render_clean_preview_from_ledger() {
    [[ "$DRY_RUN" == true && -f "$CLEAN_PREVIEW_LEDGER_FILE" ]] || exit 4
    emit_deduplicated_dry_run_ledger > "$TMPDIR/items" || exit 5
}
main --dry-run
