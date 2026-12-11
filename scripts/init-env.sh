#!/usr/bin/env bash
# Crée .env depuis .env.example (secrets aléatoires + adresse d'accès), ou COMPLÈTE un .env existant
# avec les variables manquantes (mise à jour d'étape) sans toucher aux valeurs déjà présentes.
# Usage : scripts/init-env.sh <ip-ou-domaine> [port-nextcloud]
set -euo pipefail
cd "$(dirname "$0")/.."
HOST="${1:?usage: $0 <ip-ou-domaine> [port]}"
PORT="${2:-8080}"
rand() { head -c 160 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40; }

[ -e .env ] || { touch .env; chmod 600 .env; echo "# généré par scripts/init-env.sh" >> .env; }
added=0
while IFS= read -r line; do
  case "$line" in ''|\#*|' '*) continue;; esac
  var="${line%%=*}"
  grep -q "^${var}=" .env && continue
  val="${line#*=}"
  [ "$val" = CHANGE_ME ] && val="$(rand)"
  val="${val//cloud.example.org:8080/$HOST:$PORT}"
  val="${val//cloud.example.org/$HOST}"
  [ "$var" = NEXTCLOUD_PORT ] && val="$PORT"
  echo "$var=$val" >> .env; added=$((added + 1))
done < .env.example
echo ".env : $added variable(s) ajoutée(s) pour http://$HOST:$PORT (identifiants admin : NEXTCLOUD_ADMIN_* dans .env)"
