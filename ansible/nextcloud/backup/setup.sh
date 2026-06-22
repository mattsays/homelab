#!/bin/bash
# =============================================================================
# Initial setup: install restic and initialize the repository on Backblaze B2
# Run this once on the Nextcloud server
# =============================================================================

set -euo pipefail

SCRIPT_DIR="/root/backup"

echo "============================================="
echo "  Nextcloud Backup Setup → Backblaze (restic)"
echo "============================================="
echo ""

[ "$(id -u)" -eq 0 ] || { echo "Error: run with sudo"; exit 1; }

# ---- 1. Installa restic ----
if ! command -v restic &>/dev/null; then
    echo "Installing restic..."
    apt-get update -qq
    apt-get install -y restic
    restic self-update 2>/dev/null || true   # update to the latest version
    echo "restic installed: $(restic version)"
else
    echo "restic already installed: $(restic version)"
    echo "Updating to the latest version..."
    restic self-update 2>/dev/null || true
fi

# ---- 2. Ask for Backblaze credentials ----
echo ""
echo "Enter your Backblaze B2 credentials."
echo "Create an App Key here: https://secure.backblaze.com/app_keys.htm"
echo "(required permissions: Read + Write on the bucket)"
echo ""

# If a repository-specific env file exists next to the scripts, source it and
# use its values as defaults. This lets the setup be non-interactive if the
# credentials are already provided in backblaze.env.
if [ -f "$SCRIPT_DIR/backblaze.env" ]; then
    echo "Found $SCRIPT_DIR/backblaze.env — using its values as defaults"
    # shellcheck disable=SC1090
    source "$SCRIPT_DIR/backblaze.env"

    # Support multiple possible variable names coming from different examples
    BB2_ACCOUNT_ID="${B2_ACCOUNT_ID:-${AWS_ACCESS_KEY_ID:-${BB2_ACCOUNT_ID:-}}}"
    BB2_APP_KEY="${B2_ACCOUNT_KEY:-${AWS_SECRET_ACCESS_KEY:-${BB2_APP_KEY:-}}}"

    # Prefer an explicit RESTIC_REPOSITORY if provided
    RESTIC_REPO="${RESTIC_REPOSITORY:-${RESTIC_REPO:-}}"

    BB2_BUCKET="puccia-nextcloud"
    BB2_PATH="/"
fi

# Prompt for missing values, showing any defaults loaded from backblaze.env
read -rp  "Application Key ID (Account ID) [${BB2_ACCOUNT_ID:-}]: " input
BB2_ACCOUNT_ID="${input:-$BB2_ACCOUNT_ID}"
if [ -z "${BB2_ACCOUNT_ID:-}" ]; then
    echo "Error: Application Key ID is required."; exit 1
fi

read -rsp "Application Key (secret) [press Enter to keep existing]:         " input_key; echo ""
BB2_APP_KEY="${input_key:-$BB2_APP_KEY}"
if [ -z "${BB2_APP_KEY:-}" ]; then
    echo "Error: Application Key is required."; exit 1
fi

read -rp  "Backblaze B2 bucket name [${BB2_BUCKET:-}]:          " input
BB2_BUCKET="${input:-$BB2_BUCKET}"
read -rp  "Path prefix in the bucket [${BB2_PATH:-/restic}]: " input
BB2_PATH="${input:-${BB2_PATH:-/restic}}"

# Build RESTIC_REPO from bucket/path if not already provided by RESTIC_REPO
RESTIC_REPO="${RESTIC_REPO:-b2:${BB2_BUCKET}:${BB2_PATH}}"

RESTIC_REPO="b2:${BB2_BUCKET}:${BB2_PATH}"

# ---- 3. Encryption password ----
echo ""
echo "Restic encrypts all data. Choose a STRONG password and store it safely."
echo "Without this password it will be IMPOSSIBLE to recover your backups."
echo ""

PASSWORD_FILE="/etc/restic/password"
mkdir -p /etc/restic
chmod 700 /etc/restic

if [ -f "$PASSWORD_FILE" ]; then
    echo "Password file already exists at $PASSWORD_FILE."
    read -rp "Overwrite it? (y/N): " OVERWRITE
    if [[ ! "$OVERWRITE" =~ ^[sS]$ ]]; then
        echo "Keeping the existing password."
    else
        read -rsp "New password: " RESTIC_PW; echo ""
        read -rsp "Confirm password: " RESTIC_PW2; echo ""
        [ "$RESTIC_PW" = "$RESTIC_PW2" ] || { echo "Passwords do not match."; exit 1; }
        echo "$RESTIC_PW" > "$PASSWORD_FILE"
        chmod 600 "$PASSWORD_FILE"
        echo "Password saved to $PASSWORD_FILE"
    fi
else
    # If a backblaze_passwd file exists next to the scripts, use it as the
    # password source (convenience for non-interactive setups).
    if [ -f "$SCRIPT_DIR/backblaze_passwd" ]; then
        echo "Found $SCRIPT_DIR/backblaze_passwd — installing to $PASSWORD_FILE"
        cp "$SCRIPT_DIR/backblaze_passwd" "$PASSWORD_FILE"
        chmod 600 "$PASSWORD_FILE"
        echo "Password saved to $PASSWORD_FILE"
    else
        read -rsp "Password: " RESTIC_PW; echo ""
        read -rsp "Confirm: " RESTIC_PW2; echo ""
        [ "$RESTIC_PW" = "$RESTIC_PW2" ] || { echo "Passwords do not match."; exit 1; }
        echo "$RESTIC_PW" > "$PASSWORD_FILE"
        chmod 600 "$PASSWORD_FILE"
        echo "Password saved to $PASSWORD_FILE"
    fi
fi

# ---- 4. Update variables in scripts ----
echo ""
echo "Updating variables in scripts..."
for script in "$SCRIPT_DIR/backup.sh" "$SCRIPT_DIR/restore.sh"; do
    if [ -f "$script" ]; then
        sed -i \
            -e "s|il-tuo-account-id|$BB2_ACCOUNT_ID|g" \
            -e "s|la-tua-app-key|$BB2_APP_KEY|g" \
            -e "s|b2:il-tuo-bucket-nextcloud:/restic|$RESTIC_REPO|g" \
            "$script"
        chmod 700 "$script"
        echo "  ✅ $script"
    fi
done

# ---- 5. Test Backblaze connection ----
echo ""
echo "Testing connection to Backblaze B2..."
export B2_ACCOUNT_ID="$BB2_ACCOUNT_ID"
export B2_ACCOUNT_KEY="$BB2_APP_KEY"
export RESTIC_PASSWORD_FILE="$PASSWORD_FILE"

if restic -r "$RESTIC_REPO" snapshots &>/dev/null; then
    echo "Repository already exists and is accessible."
else
    echo "Repository not found — initializing it now..."
    restic -r "$RESTIC_REPO" init \
        || { echo "Initialization failed. Check credentials and bucket name."; exit 1; }
    echo "Repository initialized at: $RESTIC_REPO"
fi

# ---- 6. Install cron job ----
echo ""
CRON_FILE="/etc/cron.d/backup"
cat > "$CRON_FILE" <<EOF
# Daily Nextcloud backup → Backblaze B2 with restic — 04:00
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 4 * * * root $SCRIPT_DIR/backup.sh >> /var/log/backup.log 2>&1
EOF
chmod 644 "$CRON_FILE"
echo "Cron job installed: every day at 04:00"

# ---- 7. Directories and logs ----
mkdir -p /var/backups/nextcloud/db
chmod 700 /var/backups/nextcloud
touch /var/log/backup.log /var/log/restore.log

# ---- Done ----
echo ""
echo "============================================="
echo "  SETUP COMPLETED"
echo "============================================="
echo ""
echo "Next steps:"
echo ""
echo "  1. Verify Docker AIO volume paths in backup.sh:"
echo "     docker volume inspect nextcloud_aio_nextcloud"
echo ""
echo "  2. Run a test backup:"
echo "     sudo $SCRIPT_DIR/backup.sh"
echo ""
echo "  3. Check snapshots:"
echo "     B2_ACCOUNT_ID=$BB2_ACCOUNT_ID B2_ACCOUNT_KEY=*** \\"
echo "     restic -r $RESTIC_REPO snapshots"
echo ""
echo "  4. To restore:"
echo "     sudo $SCRIPT_DIR/restore.sh             # list snapshots"
echo "     sudo $SCRIPT_DIR/restore.sh latest      # latest backup"
echo "     sudo $SCRIPT_DIR/restore.sh <id>        # specific snapshot"
echo ""
echo "IMPORTANT: store the password somewhere safe!"
echo "Password file: $PASSWORD_FILE"
echo ""