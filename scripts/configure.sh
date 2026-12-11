#!/bin/sh
# Configuration post-installation de Nextcloud, idempotente.
# Branché sur le hook "before-starting" de l'image officielle (exécuté à chaque démarrage,
# après l'installation automatique). Relançable à la main :
#   docker compose exec nextcloud /docker-entrypoint-hooks.d/before-starting/10-office364.sh --strict
set -eu

MARKER=/tmp/office364-configure.done
rm -f "$MARKER"

occ() {
  if [ "$(id -u)" = 0 ]; then runuser -u www-data -- php /var/www/html/occ "$@"
  else php /var/www/html/occ "$@"; fi
}
log() { echo "[office364] $*"; }

configure() {
  if ! occ status --output=json | grep -Eq '"installed": ?true'; then
    log "Nextcloud non installé, rien à configurer"; return 0
  fi

  # Domaines de confiance (l'image ne les applique qu'à l'installation : on les réapplique)
  i=1
  for d in ${NEXTCLOUD_TRUSTED_DOMAINS:-}; do
    occ config:system:set trusted_domains "$i" --value="$d" >/dev/null; i=$((i + 1))
  done
  # Nom interne utilisé par OnlyOffice pour récupérer les Documents
  occ config:system:set trusted_domains "$i" --value="nextcloud" >/dev/null

  # Cache et verrous (Redis configuré par l'image via REDIS_HOST*)
  occ config:system:set memcache.local --value='\OC\Memcache\APCu' >/dev/null
  occ config:system:set memcache.distributed --value='\OC\Memcache\Redis' >/dev/null
  occ config:system:set memcache.locking --value='\OC\Memcache\Redis' >/dev/null
  occ config:system:set filelocking.enabled --type=boolean --value=true >/dev/null

  # Tâches de fond : cron (conteneur "cron")
  occ background:cron >/dev/null

  # Pas de fichiers d'exemple (images, etc.) dans les nouveaux espaces
  occ config:system:set skeletondirectory --value="" >/dev/null
  occ config:system:set default_phone_region --value="${NC_REPAIR_PHONE_REGION:-FR}" >/dev/null
  occ config:system:set maintenance_window_start --type=integer --value=1 >/dev/null

  # Maintenance coûteuse, une seule fois
  if [ -z "$(occ config:app:get core office364_repaired 2>/dev/null || true)" ]; then
    occ db:add-missing-indices >/dev/null 2>&1 || true
    occ maintenance:repair --include-expensive >/dev/null 2>&1 || true
    occ config:app:set core office364_repaired --value=1 >/dev/null
  fi

  # Groupes (l'ajout d'un groupe existant est ignoré)
  for g in "Élèves" "Enseignants" "admin"; do
    out=$(occ group:add "$g" 2>&1) || {
      echo "$out" | grep -qi 'exist' || { echo "$out"; return 1; }
    }
  done

  # Apps : pas de contenu hors Documents
  occ app:disable photos >/dev/null 2>&1 || true

  # Liste blanche des formats
  occ app:enable files_accesscontrol >/dev/null 2>&1 || occ app:install files_accesscontrol
  if [ "$(id -u)" = 0 ]; then runuser -u www-data -- php /office364/add-rule.php
  else php /office364/add-rule.php; fi

  # OnlyOffice (étape 2)
  if [ -n "${ONLYOFFICE_JWT_SECRET:-}" ]; then
    occ config:system:set allow_local_remote_servers --type=boolean --value=true >/dev/null
    occ app:enable onlyoffice >/dev/null 2>&1 || occ app:install onlyoffice
    occ config:app:set onlyoffice DocumentServerUrl --value="${ONLYOFFICE_PUBLIC_URL}" >/dev/null
    occ config:app:set onlyoffice DocumentServerInternalUrl --value="http://onlyoffice/" >/dev/null
    occ config:app:set onlyoffice StorageUrl --value="http://nextcloud/" >/dev/null
    occ config:app:set onlyoffice jwt_secret --value="${ONLYOFFICE_JWT_SECRET}" >/dev/null
    occ config:app:set onlyoffice jwt_header --value="Authorization" >/dev/null
    occ config:app:set onlyoffice editFormats --value='{"csv":"false","odp":"true","ods":"true","odt":"true","rtf":"false","txt":"false"}' >/dev/null
  fi

  # Fournisseur OpenID Connect (étape 3) : app oidc + client de test (créé une seule fois)
  if [ -n "${OIDC_TEST_CLIENT_ID:-}" ]; then
    occ app:enable oidc >/dev/null 2>&1 || occ app:install oidc
    # Services internes de l'École : pas d'écran de consentement pour les clients enregistrés par l'Administrateur
    occ config:app:set oidc allow_user_settings --value=no >/dev/null
    if ! occ oidc:list 2>/dev/null | grep -q "$OIDC_TEST_CLIENT_ID"; then
      occ oidc:create "office-364 client de test" "$OIDC_TEST_REDIRECT_URI" \
        --client_id="$OIDC_TEST_CLIENT_ID" --client_secret="$OIDC_TEST_CLIENT_SECRET" --type=confidential >/dev/null
    fi
  fi

  # Vérification : verrous sur Redis
  occ config:system:get memcache.locking | grep -q Redis || { log "ERREUR: verrous hors Redis"; return 1; }
  log "configuration terminée"
}

if configure; then
  touch "$MARKER"
else
  log "ERREUR de configuration (voir ci-dessus)"
  # Comme hook, ne pas empêcher Apache de démarrer ; en manuel (--strict), échouer.
  [ "${1:-}" = "--strict" ] && exit 1
fi
exit 0
