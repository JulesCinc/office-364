#!/usr/bin/env bash
# Test d'acceptation (étape 1, issue #9) : lance une pile de test jetable (volumes vierges,
# secrets aléatoires, port local) et vérifie les critères de fin de #8.
# Prérequis : docker, curl, jq. À lancer sur la VM : tests/acceptance.sh
set -euo pipefail
cd "$(dirname "$0")/.."

for c in docker curl jq openssl python3; do command -v "$c" >/dev/null || { echo "manquant : $c"; exit 2; }; done

PROJECT=office364-test
PORT="${TEST_PORT:-18080}"
OO_PORT="${TEST_OO_PORT:-18081}"
OO="http://localhost:$OO_PORT"
BASE="http://localhost:$PORT"
WORK="$(mktemp -d)"
rand40() { head -c 160 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40; }
rand() { head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20; }
OO_SECRET="$(rand)"; OIDC_ID="$(rand40)"; OIDC_SECRET="$(rand40)"; OIDC_REDIRECT="http://localhost:9999/callback"; ADMIN_PW="$(rand)"; TEACHER_PW="$(rand)"; STUDENT_PW="$(rand)"

mkdir -p "$WORK/data"
docker run --rm -v "$WORK/data:/d" alpine chown 33:33 /d
cat > "$WORK/env" <<EOF
NEXTCLOUD_TRUSTED_DOMAINS=localhost
NEXTCLOUD_BIND=127.0.0.1
NEXTCLOUD_PORT=$PORT
OVERWRITECLIURL=$BASE
DATA_FS_TYPE=none
DATA_FS_OPTS=bind
DATA_FS_DEVICE=$WORK/data
DB_ROOT_PASSWORD=$(rand)
DB_PASSWORD=$(rand)
REDIS_PASSWORD=$(rand)
NEXTCLOUD_ADMIN_USER=admin
NEXTCLOUD_ADMIN_PASSWORD=$ADMIN_PW
ONLYOFFICE_JWT_SECRET=$OO_SECRET
ONLYOFFICE_PUBLIC_URL=$OO/
ONLYOFFICE_BIND=127.0.0.1
ONLYOFFICE_PORT=$OO_PORT
OIDC_TEST_CLIENT_ID=$OIDC_ID
OIDC_TEST_CLIENT_SECRET=$OIDC_SECRET
OIDC_TEST_REDIRECT_URI=$OIDC_REDIRECT
EOF

dc() { docker compose -p "$PROJECT" --env-file "$WORK/env" "$@"; }
cleanup() {
  dc down -v --remove-orphans >/dev/null 2>&1 || true
  docker run --rm -v "$WORK:/w" alpine rm -rf /w/data >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

ok() { echo "  OK  $*"; }
ko() { echo "  KO  $*"; echo "--- journaux nextcloud ---"; dc logs --tail 60 nextcloud 2>&1 || true; exit 1; }
ocs() { local u=$1 p=$2; shift 2; curl -sf -u "$u:$p" -H 'OCS-APIRequest: true' "$@"; }
http() { local u=$1 p=$2; shift 2; curl -s -o /dev/null -w '%{http_code}' -u "$u:$p" "$@"; }

wait_ready() {
  for _ in $(seq 1 180); do
    if curl -s "$BASE/status.php" | grep -q '"installed":true' &&
       dc exec -T nextcloud test -f /tmp/office364-configure.done 2>/dev/null; then return 0; fi
    sleep 5
  done
  ko "Nextcloud installé et configuré (timeout)"
}

echo "1. Démarrage de la pile de test"
dc up -d >/dev/null 2>&1 || true   # le healthcheck est attendu par wait_ready
wait_ready
ok "pile démarrée, Nextcloud installé, configuration appliquée"

echo "2. Connexion administrateur"
[ "$(ocs admin "$ADMIN_PW" "$BASE/ocs/v1.php/cloud/user?format=json" | jq -r .ocs.meta.statuscode)" = 100 ] \
  && ok "connexion admin" || ko "connexion admin"

echo "3. Groupes"
groups="$(ocs admin "$ADMIN_PW" "$BASE/ocs/v1.php/cloud/groups?format=json")"
for g in "Élèves" "Enseignants" "admin"; do
  echo "$groups" | jq -e --arg g "$g" '.ocs.data.groups | index($g)' >/dev/null && ok "groupe $g" || ko "groupe $g"
done

echo "4. Utilisateurs"
ocs admin "$ADMIN_PW" -X POST "$BASE/ocs/v1.php/cloud/users?format=json" \
  -d userid=teacher --data-urlencode "password=$TEACHER_PW" --data-urlencode "groups[]=Enseignants" >/dev/null || ko "création Enseignant"
ocs admin "$ADMIN_PW" -X POST "$BASE/ocs/v1.php/cloud/users?format=json" \
  -d userid=student --data-urlencode "password=$STUDENT_PW" --data-urlencode "groups[]=Élèves" >/dev/null || ko "création Élève"
ok "Enseignant et Élève créés"

echo "5. Envoi, dossier, partage"
printf 'contenu de test' > "$WORK/doc"
for f in test.docx test.odt test.pdf; do
  [ "$(http teacher "$TEACHER_PW" -T "$WORK/doc" "$BASE/remote.php/dav/files/teacher/$f")" = 201 ] && ok "envoi $f" || ko "envoi $f"
done
[ "$(http teacher "$TEACHER_PW" -X MKCOL "$BASE/remote.php/dav/files/teacher/Cours")" = 201 ] && ok "création de dossier" || ko "création de dossier"
code="$(ocs teacher "$TEACHER_PW" -X POST "$BASE/ocs/v2.php/apps/files_sharing/api/v1/shares?format=json" \
  -d path=/test.docx -d shareType=1 --data-urlencode "shareWith=Élèves" | jq -r .ocs.meta.statuscode)"
[ "$code" = 200 ] && ok "partage avec le groupe Élèves" || ko "partage (statuscode $code)"

echo "6. L'Élève voit et télécharge le Document partagé"
[ "$(http student "$STUDENT_PW" "$BASE/remote.php/dav/files/student/test.docx")" = 200 ] \
  && ok "téléchargement par l'Élève" || ko "téléchargement par l'Élève"

echo "7. Fichiers non autorisés refusés"
printf 'texte' > "$WORK/fake"
for spec in "teacher:$TEACHER_PW:image.jpg" "teacher:$TEACHER_PW:faux.png" "admin:$ADMIN_PW:admin.jpg"; do
  IFS=: read -r u p f <<<"$spec"
  [ "$(http "$u" "$p" -T "$WORK/fake" "$BASE/remote.php/dav/files/$u/$f")" = 403 ] && ok "$f refusé pour $u (403)" || ko "$f non refusé pour $u"
done

echo "8. Vue d'ensemble : base et verrouillage"
dc exec -T -u www-data nextcloud php occ config:system:get memcache.locking | grep -q Redis && ok "verrous sur Redis" || ko "verrous hors Redis"
dc exec -T -u www-data nextcloud php -f cron.php >/dev/null 2>&1 && ok "passage de cron" || ko "passage de cron"
checks="$(dc exec -T -u www-data nextcloud php occ setupchecks --output=json 2>/dev/null || true)"
echo "$checks" | jq -r '[to_entries[] | .key as $c | .value[] | select(.severity!="success") | "      [\(.severity)] \($c): \(.name // "?")"] | .[]' || true
bad="$(echo "$checks" | jq '[to_entries[] | .key as $c | .value[] | select((.severity=="error" and ($c=="database" or $c=="system")) or (.severity=="warning" and ($c=="database" or ((.name // "")|test("lock|cache|redis|database";"i")))))] | length')"
[ "$bad" = 0 ] && ok "aucune erreur base/verrouillage" || ko "$bad alerte(s) base/verrouillage"

echo "9. Persistance après down / up"
dc down >/dev/null 2>&1
dc up -d >/dev/null 2>&1 || true
wait_ready
[ "$(http student "$STUDENT_PW" "$BASE/remote.php/dav/files/student/test.docx")" = 200 ] \
  && ok "utilisateurs, Document et partage conservés" || ko "persistance"

echo "10. Idempotence de la configuration"
dc exec -T nextcloud /docker-entrypoint-hooks.d/before-starting/10-office364.sh --strict >/dev/null || ko "relance du script"
n="$(dc exec -T -u www-data nextcloud php /office364/add-rule.php --count | tail -1)"
ng="$(ocs admin "$ADMIN_PW" "$BASE/ocs/v1.php/cloud/groups?format=json" | jq '.ocs.data.groups | length')"
[ "$n" = 1 ] && ok "une seule règle de liste blanche" || ko "règles : $n"
[ "$ng" = 3 ] && ok "3 groupes, pas de doublon" || ko "groupes : $ng"

echo "11. OnlyOffice : Document Server, connecteur, récupération du Document"
for _ in $(seq 1 60); do curl -s "$OO/healthcheck" | grep -q true && break; sleep 5; done
curl -s "$OO/healthcheck" | grep -q true && ok "Document Server répond" || ko "Document Server (healthcheck)"
dc exec -T -u www-data nextcloud php occ config:app:get onlyoffice DocumentServerUrl | grep -q "$OO" && ok "connecteur configuré" || ko "connecteur non configuré"

python3 - "$WORK/edit.docx" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1], 'w')
z.writestr('[Content_Types].xml', '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
z.writestr('_rels/.rels', '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
z.writestr('word/document.xml', '<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Bonjour office-364</w:t></w:r></w:p></w:body></w:document>')
z.close()
PY
[ "$(http teacher "$TEACHER_PW" -T "$WORK/edit.docx" "$BASE/remote.php/dav/files/teacher/edit.docx")" = 201 ] && ok "envoi d'un vrai .docx" || ko "envoi edit.docx"
fid="$(curl -s -u "teacher:$TEACHER_PW" -X PROPFIND -H 'Depth: 0' --data '<d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns"><d:prop><oc:fileid/></d:prop></d:propfind>' "$BASE/remote.php/dav/files/teacher/edit.docx" | grep -o '<oc:fileid>[0-9]*' | grep -o '[0-9]*$')"
cfg=""
for u in "ocs/v2.php/apps/onlyoffice/api/v1/config/$fid?format=json" "index.php/apps/onlyoffice/ajax/config/$fid"; do
  r="$(curl -s -u "teacher:$TEACHER_PW" -H 'OCS-APIRequest: true' -H 'Accept: application/json' "$BASE/$u" | jq -c 'if .ocs then .ocs.data else . end' 2>/dev/null || true)"
  if echo "$r" | jq -e '.document.url' >/dev/null 2>&1; then cfg="$r"; break; fi
done
[ -n "$cfg" ] || ko "configuration d'éditeur introuvable (aucune route ne répond)"
if echo "$cfg" | jq -e '.documentType=="word" and .document.permissions.edit==true and (.token|length>0)' >/dev/null; then
  ok "configuration d'éditeur : word, édition, signée JWT"
else
  echo "$cfg" | head -c 600; ko "configuration d'éditeur"
fi

b64u() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
jwt() {
  local h p g
  h="$(printf '{"alg":"HS256","typ":"JWT"}' | b64u)"; p="$(printf '%s' "$1" | b64u)"
  g="$(printf '%s.%s' "$h" "$p" | openssl dgst -sha256 -hmac "$OO_SECRET" -binary | b64u)"
  echo "$h.$p.$g"
}
docurl="$(echo "$cfg" | jq -r .document.url)"
body="$(jq -nc --arg u "$docurl" --arg k "k$(rand)" '{async:false,filetype:"docx",key:$k,outputtype:"pdf",title:"edit.docx",url:$u}')"
done_conv=""; resp=""
for payload in "$(jq -nc --argjson b "$body" '{payload:$b}')" "$body"; do
  resp="$(curl -s -H 'Accept: application/json' -H 'Content-Type: application/json' -H "Authorization: Bearer $(jwt "$payload")" -d "$body" "$OO/converter")"
  if echo "$resp" | jq -e '.endConvert==true and (.fileUrl|length>0)' >/dev/null 2>&1; then done_conv=1; break; fi
done
if [ -n "$done_conv" ]; then ok "le Document Server a récupéré le .docx dans Nextcloud et l'a converti en PDF"
else echo "$resp" | head -c 500; ko "conversion par le Document Server"; fi

echo "12. Fournisseur OpenID Connect"
disc="$(curl -s "$BASE/index.php/.well-known/openid-configuration")"
if echo "$disc" | jq -e '.issuer and .authorization_endpoint and .token_endpoint and .userinfo_endpoint and .jwks_uri' >/dev/null 2>&1; then
  ok "discovery : issuer $(echo "$disc" | jq -r .issuer)"
else echo "$disc" | head -c 400; ko "discovery OpenID Connect"; fi

jar="$WORK/jar"
rt="$(curl -s -c "$jar" "$BASE/login" | grep -o 'data-requesttoken="[^"]*"' | head -1 | cut -d'"' -f2)"
login_loc="$(curl -s -b "$jar" -c "$jar" -o /dev/null -w '%{http_code} %{redirect_url}' --data-urlencode "user=teacher" \
  --data-urlencode "password=$TEACHER_PW" --data-urlencode "requesttoken=$rt" "$BASE/login")"
echo "      connexion web : $login_loc"

auth() {  # $@ = options curl d'authentification ; affiche l'URL de redirection
  curl -s "$@" -o /dev/null -w '%{redirect_url}' -G "$BASE/index.php/apps/oidc/authorize" \
    --data-urlencode "client_id=$OIDC_ID" --data-urlencode "redirect_uri=$OIDC_REDIRECT" \
    -d response_type=code -d scope=openid -d state=etat-test
}
authcode=""
for mode in cookie basic; do
  if [ "$mode" = cookie ]; then loc="$(auth -b "$jar" -c "$jar")"; else loc="$(auth -u "teacher:$TEACHER_PW")"; fi
  authcode="$(echo "$loc" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p')"
  [ -n "$authcode" ] && echo "$loc" | grep -q 'state=etat-test' && { ok "code d'autorisation reçu pour le client de test (session $mode)"; break; }
  echo "      $mode : redirection $loc"; authcode=""
done
[ -n "$authcode" ] || ko "autorisation OIDC"

tok="$(curl -s -u "$OIDC_ID:$OIDC_SECRET" -d grant_type=authorization_code --data-urlencode "code=$authcode" \
  --data-urlencode "redirect_uri=$OIDC_REDIRECT" "$BASE/index.php/apps/oidc/token")"
if echo "$tok" | jq -e '(.access_token|length>0) and (.id_token|length>0)' >/dev/null 2>&1; then
  ok "jeton d'accès et ID token émis (secret client vérifié)"
else echo "$tok" | head -c 400; ko "échange du code"; fi

ui="$(curl -s -H "Authorization: Bearer $(echo "$tok" | jq -r .access_token)" "$BASE/index.php/apps/oidc/userinfo")"
if echo "$ui" | jq -e '.sub=="teacher" or .preferred_username=="teacher"' >/dev/null 2>&1; then
  ok "userinfo : identité de l'Enseignant"
else echo "$ui" | head -c 400; ko "userinfo"; fi

before="$(dc exec -T -u www-data nextcloud php occ oidc:list | grep -c "$OIDC_ID" || true)"
dc exec -T nextcloud /docker-entrypoint-hooks.d/before-starting/10-office364.sh --strict >/dev/null || ko "relance du script (OIDC)"
after="$(dc exec -T -u www-data nextcloud php occ oidc:list | grep -c "$OIDC_ID" || true)"
[ "$before" -ge 1 ] && [ "$before" = "$after" ] && ok "un seul client de test, relance idempotente" || ko "client de test : $before avant, $after après"

echo
echo "ACCEPTATION OK"
