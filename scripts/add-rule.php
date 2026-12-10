<?php
// Crée (une seule fois) la règle globale Files access control :
// refuser tout fichier dont le type MIME n'est pas un Document (OOXML, ODF, PDF) ou un dossier.
// Idempotent. Lancé par configure.sh en tant que www-data.
define('OC_CONSOLE', 1);
require_once '/var/www/html/lib/base.php';
\OC::$server->getAppManager()->loadApps();

$class = 'OCA\\FilesAccessControl\\Operation';
$regex = '/^(application\/vnd\.openxmlformats-officedocument\..+|application\/vnd\.oasis\.opendocument\..+|application\/pdf|httpd\/unix-directory)$/';

$manager = \OC::$server->get(\OCA\WorkflowEngine\Manager::class);
$scope = new \OCA\WorkflowEngine\Helper\ScopeContext(\OCP\WorkflowEngine\IManager::SCOPE_ADMIN);

$existing = $manager->getAllOperations($scope);
if (in_array('--count', $argv ?? [], true)) {
    echo count($existing[$class] ?? []) . "
";
    exit(0);
}
if (!empty($existing[$class])) {
    echo "[office364] regle Documents uniquement deja presente\n";
    exit(0);
}

$manager->addOperation(
    $class,
    'office-364 : Documents uniquement',
    [['class' => 'OCA\\WorkflowEngine\\Check\\FileMimeType', 'operator' => '!matches', 'value' => $regex]],
    'deny',
    $scope,
    'OCA\\WorkflowEngine\\Entity\\File',
    []
);
echo "[office364] regle Documents uniquement creee\n";
