#!/bin/sh
# Configuration post-installation de Nextcloud pour l'École (étape 1, #8, spec #9).
#
# Exécuté automatiquement par l'image officielle, une seule fois, juste après la
# première installation (hook post-installation, en tant que www-data). Il est
# idempotent : chaque étape vérifie l'état avant d'agir, on peut donc le relancer
# à la main sans rien créer en double :
#
#   docker compose exec -u www-data nextcloud /docker-entrypoint-hooks.d/post-installation/10-setup.sh
set -eu

NEXTCLOUD_DIR=/var/www/html

occ() {
  php "$NEXTCLOUD_DIR/occ" --no-interaction "$@"
}

ok() { printf '[ok]   %s\n' "$*"; }
done_() { printf '[fait] %s\n' "$*"; }

# act COMMANDE... : lance une commande occ qui modifie l'état ; sa sortie n'est
# affichée que si elle échoue, puis le script s'arrête.
act() {
  if ! output="$(occ "$@" 2>&1)"; then
    printf '[ERREUR] occ %s\n%s\n' "$*" "$output" >&2
    exit 1
  fi
}

# set_system CLÉ VALEUR [options occ…] : pose une valeur de config.php si elle
# est absente ou différente (options : par exemple --type=integer).
# config:system:get échoue si la clé n'existe pas : une clé absente n'est donc
# pas confondue avec une valeur vide.
set_system() {
  key="$1" value="$2"
  shift 2
  if current="$(occ config:system:get "$key" 2>/dev/null)" && [ "$current" = "$value" ]; then
    ok "$key = $value"
  else
    act config:system:set "$key" --value="$value" "$@"
    done_ "$key = $value"
  fi
}

# app_state APP : affiche « enabled », « disabled » ou « absent ».
app_state() {
  occ app:list --output=json | php -r '
    $apps = json_decode(stream_get_contents(STDIN), true);
    if (isset($apps["enabled"][$argv[1]])) { echo "enabled"; }
    elseif (isset($apps["disabled"][$argv[1]])) { echo "disabled"; }
    else { echo "absent"; }' "$1"
}

group_exists() {
  occ group:list --output=json | php -r '
    $groups = json_decode(stream_get_contents(STDIN), true);
    exit(array_key_exists($argv[1], $groups) ? 0 : 1);' "$1"
}

# --- Cache et verrous de fichiers --------------------------------------------

# Cache local APCu ; cache distribué et verrous de fichiers transactionnels sur
# Redis (l'image les configure déjà quand REDIS_HOST est défini : on vérifie).
set_system memcache.local '\OC\Memcache\APCu'
set_system memcache.distributed '\OC\Memcache\Redis'
set_system memcache.locking '\OC\Memcache\Redis'

# --- Tâches de fond -----------------------------------------------------------

# Exécutées toutes les 5 minutes par le conteneur `cron`.
if [ "$(occ config:app:get core backgroundjobs_mode 2>/dev/null || true)" = cron ]; then
  ok "tâches de fond en mode cron"
else
  act background:cron
  done_ "tâches de fond en mode cron"
fi
# Les tâches lourdes quotidiennes tournent la nuit (fenêtre de 4 h à partir de
# 1 h UTC), pas pendant les cours.
set_system maintenance_window_start 1 --type=integer

# --- Groupes ------------------------------------------------------------------

# Identifiants sans accents (URL, scripts), noms affichés avec accents.
# Le groupe admin est créé par Nextcloud à l'installation.
for group in "eleves:Élèves" "enseignants:Enseignants"; do
  gid="${group%%:*}"
  name="${group#*:}"
  if group_exists "$gid"; then
    ok "groupe $gid ($name)"
  else
    act group:add --display-name "$name" "$gid"
    done_ "groupe $gid ($name)"
  fi
done

# --- Contenus qui ne sont pas des Documents -----------------------------------

# Pas d'auto-inscription : aucune app d'inscription n'est installée. On
# désactive les apps qui mettent en avant des contenus hors Documents.
for app in photos; do
  if [ "$(app_state "$app")" = enabled ]; then
    act app:disable "$app"
    done_ "app $app désactivée"
  else
    ok "app $app désactivée"
  fi
done

# Pas de fichiers d'exemple (images, Markdown…) dans l'espace des nouveaux
# comptes : la liste blanche les refuserait à la première connexion.
set_system skeletondirectory ''
set_system templatedirectory ''

# --- Liste blanche des Documents ----------------------------------------------

case "$(app_state files_accesscontrol)" in
  enabled)
    ok "app files_accesscontrol activée" ;;
  disabled)
    act app:enable files_accesscontrol
    done_ "app files_accesscontrol activée" ;;
  *)
    act app:install files_accesscontrol
    done_ "app files_accesscontrol installée et activée" ;;
esac

# Règle globale : bloquer l'accès à tout fichier dont le type MIME n'est pas
# celui d'un Document (OOXML, ODF, PDF) ou d'un dossier. Elle s'applique à tous
# les utilisateurs, Administrateurs compris.
#
# occ ne sait pas créer de règle, et l'API OCS du moteur de flux n'est pas
# joignable ici : l'image exécute ce hook avant de démarrer Apache. On passe
# donc par l'API PHP du moteur de flux (celle qu'utilise l'API OCS), ce qui
# marche aussi quand on relance le script à la main.
php <<'PHP'
<?php
declare(strict_types=1);

require_once '/var/www/html/lib/base.php';

use OCA\WorkflowEngine\Helper\ScopeContext;
use OCA\WorkflowEngine\Manager;
use OCP\WorkflowEngine\IManager;

const OPERATION = 'OCA\FilesAccessControl\Operation';
const ENTITY = 'OCA\WorkflowEngine\Entity\File';
const CHECK = 'OCA\WorkflowEngine\Check\FileMimeType';
const WHITELIST = '/^(application\/vnd\.openxmlformats-officedocument\..+'
    . '|application\/vnd\.oasis\.opendocument\..+'
    . '|application\/pdf'
    . '|httpd\/unix-directory)$/i';
const NAME = 'Liste blanche des Documents';

// Comme occ : charger les apps pour que files_accesscontrol soit disponible.
\OCP\Server::get(\OCP\App\IAppManager::class)->loadApps();

$manager = \OCP\Server::get(Manager::class);
$scope = new ScopeContext(IManager::SCOPE_ADMIN);

foreach ($manager->getOperations(OPERATION, $scope) as $rule) {
    $checkIds = json_decode((string)$rule['checks'], true) ?: [];
    foreach ($manager->getChecks($checkIds) as $check) {
        if ($check['class'] === CHECK && $check['operator'] === '!matches'
            && $check['value'] === WHITELIST) {
            echo "[ok]   règle « " . NAME . " »\n";
            exit(0);
        }
    }
}

$manager->addOperation(
    OPERATION,
    NAME,
    [['class' => CHECK, 'operator' => '!matches', 'value' => WHITELIST]],
    '',
    $scope,
    ENTITY,
    []
);
echo "[fait] règle « " . NAME . " »\n";
PHP
