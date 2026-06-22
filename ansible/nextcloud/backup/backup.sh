#!/bin/bash
# =============================================================================
# Nextcloud AIO → Backblaze B2 Backup with RESTIC
# Compatible with: Ubuntu/Debian, Nextcloud All-in-One (AIO), PostgreSQL
# Restic: deduplication + compression + end-to-end encryption
# =============================================================================

set -euo pipefail

# Directory of this script
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# If a repository-specific env file exists, source it. This allows setting
# credentials and RESTIC_REPOSITORY/RESTIC_PASSWORD_FILE from
# backblaze.env placed next to these scripts.
if [ -f "$SCRIPT_DIR/backblaze.env" ]; then
    # shellcheck disable=SC1090
    source "$SCRIPT_DIR/backblaze.env"
    # allow RESTIC_REPOSITORY from env to override RESTIC_REPO below
    RESTIC_REPO="${RESTIC_REPOSITORY:-${RESTIC_REPO:-}}"
fi

# If a plaintext password file is present next to the scripts, use it by default
if [ -z "${RESTIC_PASSWORD_FILE:-}" ] && [ -f "$SCRIPT_DIR/backblaze_passwd" ]; then
    RESTIC_PASSWORD_FILE="$SCRIPT_DIR/backblaze_passwd"
fi

# -----------------------------------------------------------------------------
# CONFIGURATION — edit these values before using the script
# Values can be provided by a backblaze.env file placed next to this script.
# -----------------------------------------------------------------------------
export B2_ACCOUNT_ID="${B2_ACCOUNT_ID:-il-tuo-account-id}"         # Backblaze Application Key ID
export B2_ACCOUNT_KEY="${B2_ACCOUNT_KEY:-la-tua-app-key}"            # Backblaze Application Key

RESTIC_REPO="${RESTIC_REPO:-b2:il-tuo-bucket-nextcloud:/restic}"  # Restic repository on B2
export RESTIC_PASSWORD_FILE="${RESTIC_PASSWORD_FILE:-/etc/restic/password}" # File containing the encryption password

# By default try the common Docker named volumes used by Nextcloud AIO
NC_AIO_DATA_DIR="/var/lib/docker/volumes/nextcloud_aio_nextcloud/_data"
NC_AIO_CONFIG_DIR="/var/lib/docker/volumes/nextcloud_aio_nextcloud_config/_data"
NC_AIO_DB_CONTAINER="nextcloud-aio-database"

# If the compose in this repository is used the master container name is
# `nextcloud-aio-mastercontainer` and it creates/manages other containers.
NC_AIO_MASTER_CONTAINER="nextcloud-aio-mastercontainer"

# Helper: given a container name, try to map useful mount points to host paths
resolve_host_paths_from_container() {
    local container="$1"
    # require docker
    command -v docker >/dev/null 2>&1 || return 1

    # Get mounts: format "Destination:Name" pairs
    # If a mount is a bind mount, Name will be empty and Source is the host path.
    # We'll inspect .Mounts and parse Source and Destination.
    docker inspect --format '{{range .Mounts}}{{printf "%s|%s|%s\n" .Destination .Source .Name}}{{end}}' "$container" 2>/dev/null || return 1
}

# Attempt to auto-detect data/config host paths from the master container
autodetect_paths() {
    # prefer an explicitly set path
    [ -n "${NC_AIO_DATA_DIR_OVERRIDE:-}" ] && NC_AIO_DATA_DIR="$NC_AIO_DATA_DIR_OVERRIDE"
    [ -n "${NC_AIO_CONFIG_DIR_OVERRIDE:-}" ] && NC_AIO_CONFIG_DIR="$NC_AIO_CONFIG_DIR_OVERRIDE"

    # If already points to an existing directory on host, done
    [ -d "$NC_AIO_DATA_DIR" ] && [ -d "$NC_AIO_CONFIG_DIR" ] && return 0

    # Try to inspect master container to find mounts
    if docker ps --format '{{.Names}}' | grep -q "${NC_AIO_MASTER_CONTAINER}"; then
        local out
        out=$(resolve_host_paths_from_container "$NC_AIO_MASTER_CONTAINER" ) || out=""
        if [ -n "$out" ]; then
            # Each line: Destination|Source|Name
            while IFS= read -r line; do
                dest="${line%%|*}"
                rest="${line#*|}"
                src="${rest%%|*}"
                name="${rest#*|}"

                # common destinations: /mnt/ncdata, /mnt/docker-aio-config or /mnt/docker-aio-config
                case "$dest" in
                    */ncdata|/mnt/ncdata|/var/www/html/data)
                        [ -n "$src" ] && NC_AIO_DATA_DIR="$src"
                        ;;
                    /mnt/docker-aio-config|/mnt/docker-aio-config/_data|/config|/etc/nextcloud)
                        [ -n "$src" ] && NC_AIO_CONFIG_DIR="$src"
                        ;;
                esac

                # If mount is a named volume, src may be like /var/lib/docker/volumes/<name>/_data
                if [ -z "$src" ] && [ -n "$name" ]; then
                    hostpath="/var/lib/docker/volumes/${name}/_data"
                    case "$dest" in
                        */ncdata|/mnt/ncdata|/var/www/html/data)
                            NC_AIO_DATA_DIR="$hostpath"
                            ;;
                        /mnt/docker-aio-config|/config|/etc/nextcloud)
                            NC_AIO_CONFIG_DIR="$hostpath"
                            ;;
                    esac
                fi
            done <<<"$out"
        fi
    fi

    # Final sanity: if detected paths don't exist, keep defaults but log
    [ -d "$NC_AIO_DATA_DIR" ] || log "WARNING: data dir not found: $NC_AIO_DATA_DIR (will still be passed to restic but may fail)"
    [ -d "$NC_AIO_CONFIG_DIR" ] || log "WARNING: config dir not found: $NC_AIO_CONFIG_DIR (will still be passed to restic but may fail)"
}

DB_DUMP_DIR="/var/backups/nextcloud/db"           # Temporary directory for DB dump
LOG_FILE="/var/log/backup.log"
RETENTION_DAYS=7                                  # Keep backups for the last 7 days
NOTIFY_EMAIL=""                                   # Notification email (empty = disabled)

# -----------------------------------------------------------------------------
# FUNCTIONS
# -----------------------------------------------------------------------------

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

error_exit() {
    log "ERROR: $1"
    send_notification "ERROR" "$1"
    enable_nextcloud
    exit 1
}

send_notification() {
    local status="$1" message="$2"
    [ -n "$NOTIFY_EMAIL" ] && echo "$message" | \
        mail -s "Nextcloud Backup [$status] - $(hostname)" "$NOTIFY_EMAIL" 2>/dev/null || true
}

disable_nextcloud() {
    log "Maintenance mode ON..."
    docker exec --user www-data nextcloud-aio-nextcloud \
        php occ maintenance:mode --on >>"$LOG_FILE" 2>&1 \
        || error_exit "Unable to enable maintenance mode"
}

enable_nextcloud() {
    log "Maintenance mode OFF..."
    docker exec --user www-data nextcloud-aio-nextcloud \
        php occ maintenance:mode --off >>"$LOG_FILE" 2>&1 || true
}

dump_database() {
    # Try to find a DB container if the configured one is not running
    log "Attempting PostgreSQL dump (if DB container available)..."
    mkdir -p "$DB_DUMP_DIR"
    chmod 700 "$DB_DUMP_DIR"

    if docker ps --format '{{.Names}}' | grep -q "${NC_AIO_DB_CONTAINER}"; then
        dbc="$NC_AIO_DB_CONTAINER"
    else
        # try to auto-detect any container with 'database' or 'postgres' in name/image
        dbc=$(docker ps --format '{{.Names}} {{.Image}}' | awk '/database|postgres/ {print $1; exit}') || true
    fi

    if [ -z "${dbc:-}" ]; then
        log "No DB container detected; skipping DB dump"
        return 0
    fi

    log "Dumping database from container: $dbc"
    docker exec "$dbc" \
        pg_dumpall -U nextcloud \
        > "$DB_DUMP_DIR/nextcloud_db.sql" \
        2>>"$LOG_FILE" \
        || error_exit "Database dump failed"
    log "DB dump completed: $(du -sh "$DB_DUMP_DIR/nextcloud_db.sql" | cut -f1)"
}

run_backup() {
    log "Starting restic backup..."

    # Ensure we autodetect latest paths before backing up
    autodetect_paths

    # Build arguments: include only existing or intentionally provided dirs
    backup_paths=()
    backup_paths+=("$NC_AIO_DATA_DIR")
    backup_paths+=("$NC_AIO_CONFIG_DIR")
    # include DB dump dir even if empty (restic will skip missing files)
    backup_paths+=("$DB_DUMP_DIR")

    # run restic with all paths
    restic -r "$RESTIC_REPO" backup \
        --verbose \
        --tag "nextcloud-aio" \
        --tag "$(date '+%Y-%m-%d')" \
        "${backup_paths[@]}" \
        >>"$LOG_FILE" 2>&1 \
        || error_exit "Restic backup failed"
    log "Restic backup completed."
}

apply_retention() {
    log "Applying retention policy (keep-daily=$RETENTION_DAYS)..."
    restic -r "$RESTIC_REPO" forget \
        --keep-daily "$RETENTION_DAYS" \
        --prune \
        --verbose \
        >>"$LOG_FILE" 2>&1 \
        || log "WARNING: forget/prune failed (non-critical)"
    log "Retention applied."
}

check_repo() {
    log "Checking repository integrity (spot check)..."
    restic -r "$RESTIC_REPO" check \
        >>"$LOG_FILE" 2>&1 \
        || log "WARNING: check failed — run 'restic check --read-data' manually"
}

cleanup_dump() {
    log "Removing temporary dump..."
    rm -f "$DB_DUMP_DIR/nextcloud_db.sql"
}

# -----------------------------------------------------------------------------
# MAIN
# -----------------------------------------------------------------------------

log "======================================="
log "  NEXTCLOUD AIO BACKUP (restic) STARTED"
log "======================================="

command -v docker >/dev/null 2>&1 || error_exit "docker not found"
command -v restic >/dev/null 2>&1 || error_exit "restic not found — run setup.sh"
[ -f "$RESTIC_PASSWORD_FILE" ]    || error_exit "Password file not found: $RESTIC_PASSWORD_FILE"

docker ps --format '{{.Names}}' | grep -q "nextcloud-aio-nextcloud" \
    || error_exit "Container nextcloud-aio-nextcloud is not running"
docker ps --format '{{.Names}}' | grep -q "$NC_AIO_DB_CONTAINER" \
    || error_exit "Container $NC_AIO_DB_CONTAINER is not running"

START_TIME=$(date +%s)

disable_nextcloud
dump_database
enable_nextcloud   # riattiva subito, restic è incrementale
run_backup
apply_retention
check_repo
cleanup_dump

DURATION=$(( $(date +%s) - START_TIME ))
log "======================================="
log "  BACKUP COMPLETED — Duration: ${DURATION}s"
log "======================================="
send_notification "SUCCESS" "Nextcloud backup completed in ${DURATION}s."
exit 0