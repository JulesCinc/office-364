#!/usr/bin/env bash
# Génère .env depuis .env.example : secrets aléatoires + adresse d'accès.
# Usage : scripts/init-env.sh <ip-ou-domaine> [port]
set -euo pipefail
cd "$(dirname "$0")/.."
HOST="${1:?usage: $0 <ip-ou-domaine> [port]}"
PORT="${2:-8080}"
[ -e .env ] && { echo ".env existe déjà, rien modifié."; exit 0; }

rand() { head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24; }
cp .env.example .env
while grep -q '=CHANGE_ME$' .env; do
  sed -i "0,/=CHANGE_ME$/s//=$(rand)/" .env
done
sed -i "s/cloud\.example\.org:8080/$HOST:$PORT/; s/cloud\.example\.org/$HOST/; s/^NEXTCLOUD_PORT=.*/NEXTCLOUD_PORT=$PORT/" .env
chmod 600 .env
echo ".env créé pour http://$HOST:$PORT (identifiants admin : NEXTCLOUD_ADMIN_* dans .env)"
