#!/usr/bin/env bash
# Populate a checked-out GitHub Wiki directory from docs/.
#
# Usage:
#   scripts/sync-wiki.sh <wiki-dir>
set -euo pipefail

if [ "${1:-}" = "" ]; then
  echo "usage: $0 <wiki-dir>" >&2
  exit 1
fi

WIKI_DIR="$1"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_URL="${REPO_URL:-https://github.com/mattsays/homelab}"

if [ ! -d "$WIKI_DIR/.git" ]; then
  echo "error: ${WIKI_DIR} is not a git repository." >&2
  exit 1
fi

# Map docs/<file>.md -> Wiki page name.
declare -A PAGE_MAP=(
  ["backup.md"]="Backup"
  ["caddy.md"]="Caddy"
  ["courses.md"]="Courses"
  ["identity.md"]="Identity"
  ["immich.md"]="Immich"
  ["media.md"]="Media"
  ["network.md"]="Network"
  ["nextcloud.md"]="Nextcloud"
  ["operations.md"]="Operations"
  ["romm.md"]="RomM"
  ["secrets.md"]="Secrets"
  ["t3code.md"]="T3Code"
  ["ups.md"]="UPS"
  ["wallos.md"]="Wallos"
)

# Remove previously generated markdown pages so renamed/deleted docs disappear.
find "$WIKI_DIR" -maxdepth 1 -type f -name '*.md' -delete

# Build sed expressions to rewrite relative doc links to Wiki page names.
SED_ARGS=()
for doc_file in "${!PAGE_MAP[@]}"; do
  page_name="${PAGE_MAP[$doc_file]}"
  SED_ARGS+=(-e "s|](./${doc_file}|](${page_name}|g")
  SED_ARGS+=(-e "s|](${doc_file}|](${page_name}|g")
done
SED_ARGS+=(-e "s|](../|](${REPO_URL}/blob/main/|g")

# Copy docs/*.md and rewrite relative doc links to Wiki page names.
for src in "$REPO_ROOT"/docs/*.md; do
  base="$(basename "$src")"
  page="${PAGE_MAP[$base]:-$(basename "$base" .md)}"
  dest="${WIKI_DIR}/${page}.md"
  sed "${SED_ARGS[@]}" "$src" > "$dest"
done

cat > "$WIKI_DIR/Home.md" <<EOF
# Welcome to PucciaLabs

My home server, managed as code so everything is easy to understand, recreate, and keep running.

## Quick start

Setting up a fresh Proxmox node? Run this one command on the node:

\`\`\`bash
curl -fsSL https://raw.githubusercontent.com/mattsays/homelab/main/scripts/install.sh | bash
\`\`\`

It sets up the deploy container and downloads the base image automatically.

## Everyday use

Changes are pushed from \`builder\` (\`10.0.46.225\`, folder \`/root/homelab\`):

\`\`\`bash
colmena apply --on @active       # update everything
colmena apply --on <host>        # update one service
\`\`\`

## Where to look

### Getting around
- [Operations](Operations) — how updates, rollbacks, and common fixes work
- [Network](Network) — remote access, tunnels, and routing
- [Caddy](Caddy) — reverse proxy and web addresses
- [Secrets](Secrets) — how passwords and keys are stored safely
- [Identity](Identity) — accounts and logins (Kanidm)
- [Backup](Backup) — what is backed up and how to restore it
- [UPS](UPS) — power backup and monitoring

### Services
- [Media](Media) — movies, shows, downloads, and player
- [Immich](Immich) — photos and videos
- [RomM](RomM) — retro games and saves
- [Nextcloud](Nextcloud) — files, calendar, contacts, and notes
- [T3 Code](T3Code) — always-on coding assistant server
- [Courses](Courses) — static course hub
- [Wallos](Wallos) — subscription tracker
EOF

cat > "$WIKI_DIR/_Sidebar.md" <<EOF
**PucciaLabs**
- [Home](Home)

**Basics**
- [Operations](Operations)
- [Network](Network)
- [Caddy](Caddy)
- [Secrets](Secrets)
- [Identity](Identity)
- [Backup](Backup)
- [UPS](UPS)

**Services**
- [Media](Media)
- [Immich](Immich)
- [RomM](RomM)
- [Nextcloud](Nextcloud)
- [T3 Code](T3Code)
- [Courses](Courses)
- [Wallos](Wallos)

**Code**
- [GitHub Repository](${REPO_URL})
EOF
