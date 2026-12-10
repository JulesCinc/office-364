#!/usr/bin/env bash
# Crée le dossier local des Documents (phase sans NFS) avec le propriétaire UID/GID 33 (www-data).
# Usage : scripts/prepare-data.sh   (lit DATA_FS_DEVICE dans .env)
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="${1:-$(grep -E '^DATA_FS_DEVICE=' .env | cut -d= -f2-)}"
[ -n "$DIR" ] || { echo "DATA_FS_DEVICE vide"; exit 1; }
case "$DIR" in :*) echo "DATA_FS_DEVICE pointe vers du NFS, rien à préparer."; exit 0;; esac
sudo mkdir -p "$DIR"
docker run --rm -v "$DIR:/d" alpine chown 33:33 /d
echo "Dossier $DIR prêt (UID 33)."
