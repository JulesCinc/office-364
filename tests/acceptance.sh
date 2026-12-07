#!/usr/bin/env bash
# Script d'acceptation de l'étape 1 (#8, spec #9).
#
# Démarre la pile Compose avec la surcharge de test sur des volumes vierges,
# puis vérifie de l'extérieur, comme le verraient l'Administrateur, un
# Enseignant ou un Élève, les critères de fin de #8. Il supprime la pile et ses
# volumes à la fin, même en cas d'échec.
#
# Dépendances : bash, Docker (avec Compose >= 2.24.4), curl et jq. Si jq n'est
# pas installé, l'image Docker officielle de jq est utilisée à la place.
#
# Usage : bash tests/acceptance.sh
# Variables facultatives :
#   ACCEPTANCE_PROJECT  nom du projet Compose de test (défaut : office364-test)
#   TEST_HTTP_PORT      port HTTP publié sur 127.0.0.1 (défaut : 8080)
#   ACCEPTANCE_KEEP=1   ne supprime pas la pile à la fin (pour déboguer)
set -euo pipefail

# Git Bash (Windows) convertit les arguments qui commencent par « / » en
# chemins Windows ; on désactive cette conversion pour les appels à docker.
export MSYS_NO_PATHCONV=1

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

PROJECT="${ACCEPTANCE_PROJECT:-office364-test}"
export TEST_HTTP_PORT="${TEST_HTTP_PORT:-8080}"
BASE_URL="http://localhost:${TEST_HTTP_PORT}"
FIXTURES="tests/fixtures"
HOOK="/docker-entrypoint-hooks.d/post-installation/10-setup.sh"
JQ_IMAGE="ghcr.io/jqlang/jq:1.7.1"

# Comptes créés par le test (jamais réutilisés hors de la pile de test).
TEACHER="enseignant.test"
STUDENT="eleve.test"

WORK_DIR="$(mktemp -d)"
# Sous Git Bash, curl est un programme Windows : comme la conversion des chemins
# est désactivée, on lui donne un chemin Windows (C:/…), que bash comprend aussi.
if command -v cygpath >/dev/null 2>&1; then
  WORK_DIR="$(cygpath -m "$WORK_DIR")"
fi
PASSED=0
FAILED=0

# --- Outils -----------------------------------------------------------------

log() { printf '\n==> %s\n' "$*"; }
pass() { PASSED=$((PASSED + 1)); printf '  PASS  %s\n' "$*"; }
fail() { FAILED=$((FAILED + 1)); printf '  FAIL  %s\n' "$*"; }
die() { printf '\n[ERREUR] %s\n' "$*" >&2; exit 1; }

# check "description" commande... : enregistre un PASS ou un FAIL.
check() {
  local description="$1"; shift
  if "$@"; then pass "$description"; else fail "$description"; fi
}

# jq lit toujours son entrée standard (jamais un fichier), pour que la version
# en conteneur fonctionne aussi.
if command -v jq >/dev/null 2>&1; then
  jq() { command jq "$@"; }
else
  jq() { docker run --rm -i "$JQ_IMAGE" "$@"; }
fi

# json_ok FICHIER FILTRE [options jq...] : vrai si le filtre jq est vrai sur le
# fichier JSON.
json_ok() {
  local file="$1" filter="$2"; shift 2
  jq -e "$@" "$filter" <"$file" >/dev/null 2>&1
}

compose() {
  docker compose -p "$PROJECT" -f docker-compose.yml -f docker-compose.test.yml "$@"
}

occ() {
  compose exec -T -u www-data nextcloud php occ "$@"
}

# Valeur d'une variable dans un fichier d'environnement (sans l'interpréter).
env_value() {
  sed -n "s/^$2=//p" "$1" | tail -n 1 | tr -d '\r' \
    | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# Requête HTTP authentifiée :
#   request MÉTHODE CHEMIN IDENTIFIANT MOT_DE_PASSE [options curl...]
# Écrit le corps dans $WORK_DIR/body et affiche le code HTTP.
request() {
  local method="$1" path="$2" user="$3" password="$4"; shift 4
  curl -s -o "$WORK_DIR/body" -w '%{http_code}' -X "$method" \
    -u "$user:$password" -H 'OCS-APIRequest: true' "$@" "${BASE_URL}${path}" || true
}

# Requête OCS en JSON : ocs MÉTHODE CHEMIN IDENTIFIANT MOT_DE_PASSE [options curl...]
# Affiche le corps de la réponse.
ocs() {
  local method="$1" path="$2" user="$3" password="$4"; shift 4
  local separator='?'
  case "$path" in *\?*) separator='&' ;; esac
  request "$method" "/ocs/v2.php/${path}${separator}format=json" \
    "$user" "$password" "$@" >/dev/null
  cat "$WORK_DIR/body"
}

random_password() {
  # Assez long et varié pour la politique de mots de passe de Nextcloud.
  printf 'T3st-%s-%s' "$(date +%s)" "$RANDOM$RANDOM"
}

wait_installed() {
  local deadline=$((SECONDS + ${1:-600}))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if curl -sf "${BASE_URL}/status.php" 2>/dev/null \
      | jq -e '.installed == true and .maintenance == false' >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
  done
  return 1
}

cleanup() {
  local status=$?
  rm -rf "$WORK_DIR"
  if [ "${ACCEPTANCE_KEEP:-0}" = "1" ]; then
    log "Pile de test conservée (ACCEPTANCE_KEEP=1) : projet ${PROJECT}"
  else
    log "11. Suppression de la pile et des volumes de test"
    compose down -v --remove-orphans >/dev/null 2>&1 || true
    if docker volume ls -q --filter "label=com.docker.compose.project=${PROJECT}" | grep -q .; then
      printf '  FAIL  des volumes de test restent\n'
      status=1
    else
      printf '  PASS  pile et volumes de test supprimés\n'
    fi
  fi
  exit "$status"
}

# --- Garde-fous -------------------------------------------------------------

command -v docker >/dev/null 2>&1 || die "docker est introuvable."
command -v curl >/dev/null 2>&1 || die "curl est introuvable."
[ -f .env ] || die ".env est absent : copiez .env.example en .env et remplissez-le."
for variable in MYSQL_ROOT_PASSWORD MYSQL_PASSWORD NEXTCLOUD_ADMIN_PASSWORD REDIS_HOST_PASSWORD; do
  value="$(env_value .env "$variable")"
  [ -n "$value" ] || die "$variable est vide dans .env."
  case "$value" in
    change-me*) die "$variable a encore sa valeur d'exemple dans .env : choisissez un vrai mot de passe." ;;
  esac
done
ADMIN_USER="$(env_value .env NEXTCLOUD_ADMIN_USER)"
ADMIN_PASSWORD="$(env_value .env NEXTCLOUD_ADMIN_PASSWORD)"
TEACHER_PASSWORD="$(random_password)"
STUDENT_PASSWORD="$(random_password)x"

trap cleanup EXIT

# --- 1. Démarrage sur des volumes vierges -----------------------------------

log "1. Démarrage de la pile de test (projet ${PROJECT}) sur des volumes vierges"
compose down -v --remove-orphans >/dev/null 2>&1 || true
compose up -d --quiet-pull
if wait_installed 900; then
  pass "Nextcloud est installé (status.php : installed = true)"
else
  fail "Nextcloud est installé (status.php : installed = true)"
  compose logs --tail 50 nextcloud
  die "Nextcloud ne s'est pas installé : arrêt du test."
fi

# --- 2. Connexion de l'Administrateur ---------------------------------------

log "2. Connexion du compte Administrateur"
admin_id="$(ocs GET cloud/user "$ADMIN_USER" "$ADMIN_PASSWORD" | jq -r '.ocs.data.id // empty')" || true
check "requête OCS authentifiée en tant que ${ADMIN_USER}" test "$admin_id" = "$ADMIN_USER"

# --- 3. Groupes -------------------------------------------------------------

log "3. Groupes de l'École"
ocs GET cloud/groups "$ADMIN_USER" "$ADMIN_PASSWORD" >"$WORK_DIR/groups.json"
for group in eleves enseignants admin; do
  check "le groupe ${group} existe" \
    json_ok "$WORK_DIR/groups.json" '.ocs.data.groups | index($g) != null' --arg g "$group"
done

# --- 4. Comptes d'un Enseignant et d'un Élève --------------------------------

log "4. Création d'un Enseignant et d'un Élève (API Provisioning)"
create_user() {
  local user="$1" password="$2" group="$3"
  ocs POST cloud/users "$ADMIN_USER" "$ADMIN_PASSWORD" \
    --data-urlencode "userid=${user}" --data-urlencode "password=${password}" \
    --data-urlencode "groups[]=${group}" \
    | jq -e '.ocs.meta.statuscode == 200' >/dev/null
}
check "création de ${TEACHER} dans enseignants" create_user "$TEACHER" "$TEACHER_PASSWORD" enseignants
check "création de ${STUDENT} dans eleves" create_user "$STUDENT" "$STUDENT_PASSWORD" eleves

# --- 5. Envoi et partage de Documents par l'Enseignant ----------------------

log "5. L'Enseignant envoie des Documents, crée un dossier et partage un Document"
TEACHER_DAV="/remote.php/dav/files/${TEACHER}"
for document in exemple.docx exemple.odt exemple.pdf; do
  code="$(request PUT "${TEACHER_DAV}/${document}" "$TEACHER" "$TEACHER_PASSWORD" \
    --data-binary "@${FIXTURES}/${document}")"
  check "envoi de ${document} (HTTP ${code})" test "$code" = 201
done
code="$(request MKCOL "${TEACHER_DAV}/Cours" "$TEACHER" "$TEACHER_PASSWORD")"
check "création du dossier Cours (HTTP ${code})" test "$code" = 201

share_id="$(ocs POST apps/files_sharing/api/v1/shares "$TEACHER" "$TEACHER_PASSWORD" \
  --data-urlencode "path=/exemple.docx" --data-urlencode "shareType=1" \
  --data-urlencode "shareWith=eleves" | jq -r '.ocs.data | objects | .id // empty')" || true
check "partage de exemple.docx avec le groupe eleves" test -n "$share_id"

# --- 6. L'Élève voit et télécharge le Document partagé ----------------------

log "6. L'Élève voit et télécharge le Document partagé"
student_sees_share() {
  ocs GET "apps/files_sharing/api/v1/shares?shared_with_me=true" "$STUDENT" "$STUDENT_PASSWORD" \
    | jq -e '[.ocs.data[] | select(.uid_owner == "'"$TEACHER"'" and .file_target == "/exemple.docx")] | length == 1' \
    >/dev/null
}
student_downloads() {
  local code
  code="$(request GET "/remote.php/dav/files/${STUDENT}/exemple.docx" "$STUDENT" "$STUDENT_PASSWORD")"
  [ "$code" = 200 ] && cmp -s "$WORK_DIR/body" "${FIXTURES}/exemple.docx"
}
check "l'Élève voit exemple.docx dans ses partages" student_sees_share
check "l'Élève télécharge exemple.docx, identique à l'original" student_downloads

# --- 7. Refus des fichiers qui ne sont pas des Documents --------------------

log "7. Refus des fichiers qui ne sont pas des Documents"
for file in image.jpg texte.png; do
  code="$(request PUT "/remote.php/dav/files/${STUDENT}/${file}" "$STUDENT" "$STUDENT_PASSWORD" \
    --data-binary "@${FIXTURES}/${file}")"
  check "envoi de ${file} refusé (HTTP ${code}, attendu 403)" test "$code" = 403
done
# La liste blanche s'applique aussi aux Administrateurs.
code="$(request PUT "/remote.php/dav/files/${ADMIN_USER}/image.jpg" "$ADMIN_USER" "$ADMIN_PASSWORD" \
  --data-binary "@${FIXTURES}/image.jpg")"
check "envoi de image.jpg refusé aussi pour l'Administrateur (HTTP ${code})" test "$code" = 403

# --- 8. Vue d'ensemble : base de données et verrouillage --------------------

log "8. Vue d'ensemble : base de données et verrouillage"
occ setupchecks --output=json >"$WORK_DIR/setupchecks.json" 2>/dev/null || true
# Contrôles en erreur (tous), puis ceux qui concernent la base ou les verrous.
jq -r '[to_entries[] | .key as $c | .value | to_entries[]
        | select(.value.severity == "error") | "\($c)/\(.key) : \(.value.name)"] | .[]' \
  <"$WORK_DIR/setupchecks.json" | sed 's/^/        erreur signalée : /' || true
no_db_or_lock_error() {
  json_ok "$WORK_DIR/setupchecks.json" '[to_entries[] | .key as $c | .value | to_entries[]
          | select(.value.severity == "error")
          | select(($c + " " + .key + " " + .value.name) | test("database|db|lock|base de données|verrou"; "i"))]
         | length == 0'
}
check "setupchecks lisible" json_ok "$WORK_DIR/setupchecks.json" 'type == "object" and length > 0'
check "aucune erreur de base de données ni de verrouillage" no_db_or_lock_error
locking="$(occ config:system:get memcache.locking | tr -d '\r')" || true
check "verrouillage des fichiers sur Redis (memcache.locking = ${locking})" \
  test "$locking" = '\OC\Memcache\Redis'

# --- 9. Persistance après down / up -----------------------------------------

log "9. Persistance des données après docker compose down puis up"
compose down
compose up -d
check "Nextcloud redémarre" wait_installed 300
ocs GET cloud/users "$ADMIN_USER" "$ADMIN_PASSWORD" >"$WORK_DIR/users.json"
for user in "$TEACHER" "$STUDENT"; do
  check "le compte ${user} existe toujours" \
    json_ok "$WORK_DIR/users.json" '.ocs.data.users | index($u) != null' --arg u "$user"
done
check "le partage existe toujours et l'Élève le voit" student_sees_share
check "l'Élève télécharge toujours le Document" student_downloads

# --- 10. Idempotence du script post-installation -----------------------------

log "10. Relance du script post-installation (idempotence)"
count_groups() { ocs GET cloud/groups "$ADMIN_USER" "$ADMIN_PASSWORD" | jq '.ocs.data.groups | length'; }
count_rules() {
  ocs GET apps/workflowengine/api/v1/workflows/global "$ADMIN_USER" "$ADMIN_PASSWORD" \
    | jq '[.ocs.data[]? | .[]?] | length'
}
groups_before="$(count_groups)" || true
rules_before="$(count_rules)" || true
check "une règle de liste blanche existe (${rules_before:-0})" test "${rules_before:-0}" -ge 1
if compose exec -T -u www-data nextcloud "$HOOK" >"$WORK_DIR/hook.log" 2>&1; then
  pass "le script post-installation se relance sans erreur"
else
  fail "le script post-installation se relance sans erreur"
  sed 's/^/        /' "$WORK_DIR/hook.log"
fi
check "aucun groupe créé en double (${groups_before} -> $(count_groups))" \
  test "$(count_groups)" = "$groups_before"
check "aucune règle créée en double (${rules_before} -> $(count_rules))" \
  test "$(count_rules)" = "$rules_before"

# --- Résumé (l'étape 11 est faite par le trap) ------------------------------

printf '\nRésultat : %d PASS, %d FAIL.\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
