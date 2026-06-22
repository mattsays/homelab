#!/bin/bash
# =============================================================================
# Nextcloud AIO — RESTORE from Backblaze B2 with RESTIC
# Usage:
#   sudo ./nextcloud_restore.sh               → list available snapshots
#   sudo ./nextcloud_restore.sh latest        → restore the latest backup
#   sudo ./nextcloud_restore.sh <snapshot-id> → restore a specific snapshot
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source repository-specific env (backblaze.env) if present next to the scripts
if [ -f "$SCRIPT_DIR/backblaze.env" ]; then
    # shellcheck disable=SC1090
    source "$SCRIPT_DIR/backblaze.env"
    RESTIC_REPO="${RESTIC_REPOSITORY:-${RESTIC_REPO:-}}"
fi

# If RESTIC_PASSWORD_FILE isn't set, prefer a passwd file next to the scripts
if [ -z "${RESTIC_PASSWORD_FILE:-}" ] && [ -f "$SCRIPT_DIR/backblaze_passwd" ]; then
    RESTIC_PASSWORD_FILE="$SCRIPT_DIR/backblaze_passwd"
fi

# -----------------------------------------------------------------------------
# CONFIGURATION — must match the backup script
# -----------------------------------------------------------------------------
export B2_ACCOUNT_ID="${B2_ACCOUNT_ID:-il-tuo-account-id}"
export B2_ACCOUNT_KEY="${B2_ACCOUNT_KEY:-la-tua-app-key}"

RESTIC_REPO="${RESTIC_REPO:-b2:il-tuo-bucket-nextcloud:/restic}"
export RESTIC_PASSWORD_FILE="${RESTIC_PASSWORD_FILE:-/etc/restic/password}"

NC_AIO_DATA_DIR="/var/lib/docker/volumes/nextcloud_aio_nextcloud/_data"
NC_AIO_CONFIG_DIR="/var/lib/docker/volumes/nextcloud_aio_nextcloud_config/_data"
NC_AIO_DB_CONTAINER="nextcloud-aio-database"

RESTORE_TMP="/var/backups/nextcloud/restore_tmp"
LOG_FILE="/var/log/restore.log"

# -----------------------------------------------------------------------------
# FUNCTIONS
# -----------------------------------------------------------------------------

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

error_exit() {
    log "ERROR: $1"
    exit 1
}

list_snapshots() {
    echo ""
    echo "Available snapshots in the restic repository:"
    echo ""
    restic -r "$RESTIC_REPO" snapshots --tag nextcloud-aio
    echo ""
    echo "Usage: sudo $0 latest           # Restore the latest backup"
    echo "       sudo $0 <snapshot-id>    # Restore a specific snapshot"
    echo ""
    exit 0
}

disable_nextcloud() {
    log "Maintenance mode ON..."
    docker exec --user www-data nextcloud-aio-nextcloud \
        php occ maintenance:mode --on >>"$LOG_FILE" 2>&1 || true
}

enable_nextcloud() {
    log "Maintenance mode OFF..."
    docker exec --user www-data nextcloud-aio-nextcloud \
        php occ maintenance:mode --off >>"$LOG_FILE" 2>&1 || true
}

restore_files_from_restic() {
    local snapshot="$1"
    log "Restoring files from snapshot: $snapshot ..."
    rm -rf "$RESTORE_TMP"
    mkdir -p "$RESTORE_TMP"

    restic -r "$RESTIC_REPO" restore "$snapshot" \
        --target "$RESTORE_TMP" \
        --verbose \
        >>"$LOG_FILE" 2>&1 \
        || error_exit "Restic restore failed"

    log "Files extracted to: $RESTORE_TMP"
    ls "$RESTORE_TMP"
}

restore_database() {
    # Restic restores preserving the original path.
    # The dump is located somewhere under $RESTORE_TMP as nextcloud_db.sql
    local dump_file
    dump_file=$(find "$RESTORE_TMP" -name "nextcloud_db.sql" 2>/dev/null | head -1)
    [ -z "$dump_file" ] && error_exit "Database dump not found in the backup"

    log "Restoring database from: $dump_file"

    # Terminate active connections
    docker exec "$NC_AIO_DB_CONTAINER" \
        psql -U nextcloud -c \
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='nextcloud' AND pid <> pg_backend_pid();" \
        >>"$LOG_FILE" 2>&1 || true

    docker exec "$NC_AIO_DB_CONTAINER" \
        psql -U nextcloud -c "DROP DATABASE IF EXISTS nextcloud;" \
        >>"$LOG_FILE" 2>&1 || true

    docker exec "$NC_AIO_DB_CONTAINER" \
        psql -U nextcloud -c "CREATE DATABASE nextcloud OWNER nextcloud;" \
        >>"$LOG_FILE" 2>&1 \
        || error_exit "Database creation failed"

    docker exec -i "$NC_AIO_DB_CONTAINER" \
        psql -U nextcloud < "$dump_file" \
        >>"$LOG_FILE" 2>&1 \
        || error_exit "Database import failed"

    log "Database restored."
}

restore_data_dir() {
    local src
    src=$(find "$RESTORE_TMP" -type d -name "$(basename "$NC_AIO_DATA_DIR")" 2>/dev/null | head -1)
    [ -z "$src" ] && error_exit "User data directory not found in the backup"

    log "Restoring user data from: $src"
    if [ -d "$NC_AIO_DATA_DIR" ]; then
        mv "$NC_AIO_DATA_DIR" "${NC_AIO_DATA_DIR}.bak.$(date '+%Y%m%d_%H%M%S')"
    fi
    cp -a "$src" "$(dirname "$NC_AIO_DATA_DIR")/"
    log "User data restored."
}

restore_config_dir() {
    local src
    src=$(find "$RESTORE_TMP" -type d -name "$(basename "$NC_AIO_CONFIG_DIR")" 2>/dev/null | head -1)
    [ -z "$src" ] && error_exit "Config directory not found in the backup"

    log "Restoring configuration from: $src"
    if [ -d "$NC_AIO_CONFIG_DIR" ]; then
        mv "$NC_AIO_CONFIG_DIR" "${NC_AIO_CONFIG_DIR}.bak.$(date '+%Y%m%d_%H%M%S')"
    fi
    cp -a "$src" "$(dirname "$NC_AIO_CONFIG_DIR")/"
    log "Configuration restored."
}

fix_permissions() {
    log "Fixing permissions..."
    docker exec nextcloud-aio-nextcloud \
        chown -R www-data:www-data /var/www/html/data >>"$LOG_FILE" 2>&1 || true
}

post_restore_maintenance() {
    log "Post-restore maintenance..."
    docker exec --user www-data nextcloud-aio-nextcloud \
        php occ maintenance:repair >>"$LOG_FILE" 2>&1 || true
    docker exec --user www-data nextcloud-aio-nextcloud \
        php occ files:scan --all >>"$LOG_FILE" 2>&1 || true
    log "Maintenance completed."
}

cleanup() {
    log "Cleaning up temporary files..."
    rm -rf "$RESTORE_TMP"
}

# -----------------------------------------------------------------------------
# MAIN
# -----------------------------------------------------------------------------

log "========================================"
log "  NEXTCLOUD AIO RESTORE (restic) STARTED"
log "========================================"

[ "$(id -u)" -eq 0 ] || error_exit "Run with sudo"
command -v restic >/dev/null 2>&1 || error_exit "restic not found"
[ -f "$RESTIC_PASSWORD_FILE" ]    || error_exit "Password file not found: $RESTIC_PASSWORD_FILE"

# No arguments → list snapshots
[ $# -eq 0 ] && list_snapshots

SNAPSHOT="$1"

echo ""
echo "WARNING: current Nextcloud data will be OVERWRITTEN"
echo "   Snapshot: $SNAPSHOT"
echo ""
read -rp "Confirm? (type 'YES' to continue): " CONFIRM
[ "$CONFIRM" = "YES" ] || { echo "Restore cancelled."; exit 0; }

START_TIME=$(date +%s)

restore_files_from_restic "$SNAPSHOT"
disable_nextcloud
restore_database
restore_data_dir
restore_config_dir
fix_permissions
post_restore_maintenance
enable_nextcloud
cleanup

DURATION=$(( $(date +%s) - START_TIME ))
log "========================================"
log "  RESTORE COMPLETED — Duration: ${DURATION}s"
log "========================================"

echo ""
echo "Restore completed! Please verify Nextcloud works."
echo "Previous directories were renamed with a .bak suffix"
echo "   Log: $LOG_FILE"
exit 0