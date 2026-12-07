# Contribuer à office-364

Ce fichier contient les **règles communes** à toute l'équipe. Chaque personne a sa propre fiche de tâche dans les [Issues](https://github.com/JulesCinc/office-364/issues) ; ici, on trouve ce qui permet aux 5 parts de s'emboîter à la fin.

Vocabulaire : on emploie les termes du [Glossaire](https://github.com/JulesCinc/office-364/issues/1) (École, Élève, Enseignant, Administrateur, Document).

## 1. Choisir sa tâche

1. Ouvre l'issue épinglée **« Répartition de l'étape 1 »**.
2. Choisis une part libre, ouvre son issue et clique sur **« assign yourself »** (colonne de droite, *Assignees*).
3. Une part = une personne. Si une part est déjà assignée, prends-en une autre.

| Part | Sujet | Fichiers dont tu es propriétaire |
|---|---|---|
| 1 | Pile Docker Compose | `docker-compose.yml`, `.env.example`, `.gitignore` |
| 2 | Script de configuration post-installation | `hooks/post-installation/10-setup.sh` |
| 3 | Tests d'acceptation | `docker-compose.test.yml`, `tests/` |
| 4 | Production et documentation | `README.md` |
| 5 | Rapport et étude de coûts | `docs/rapport.md`, `docs/` (hors fichiers des autres) |

## 2. Règles de travail

- **Tu ne modifies que les fichiers de ta part.** Si tu as besoin d'un changement dans le fichier de quelqu'un d'autre, demande-le-lui dans son issue.
- **Une branche par part**, nommée `part-<n>-<sujet>` (exemple : `part-1-compose`).
- **Pas de push direct sur `main`** : tout passe par une Pull Request qui contient `Closes #<numéro de ton issue>`.
- **Aucun secret dans git** : les mots de passe vont dans `.env`, qui est ignoré. Seul `.env.example` (valeurs factices) est versionné.
- **Le contrat ci-dessous ne change pas sans accord de l'équipe.** Pour le modifier, ouvre la discussion dans [#9](https://github.com/JulesCinc/office-364/issues/9), puis mets à jour ce fichier dans une PR dédiée.

Ordre de merge prévu : **part 1 → part 2 → part 3**. Les parts 4 et 5 peuvent être mergées quand elles sont prêtes.

## 3. Contrat commun

Ce sont les noms que **tout le monde** utilise. Si chacun les respecte, les morceaux fonctionnent ensemble sans se concerter davantage.

### Services Docker Compose

| Service | Rôle |
|---|---|
| `nextcloud` | Nextcloud, image officielle variante Apache |
| `db` | MariaDB |
| `redis` | Redis (cache et verrous de fichiers), protégé par mot de passe |
| `cron` | tâches de fond, même image que `nextcloud`, lancé avec `/cron.sh` |

Seul `nextcloud` publie un port. `db` et `redis` ne publient rien.

### Volumes nommés

| Volume | Monté sur | Où en production |
|---|---|---|
| `nextcloud_html` | `/var/www/html` (service `nextcloud` et `cron`) | disque local |
| `nextcloud_data` | `/var/www/html/data` (service `nextcloud` et `cron`) | **NFS de l'École** |
| `db_data` | données MariaDB | disque local |
| `redis_data` | données Redis | disque local |

### Variables `.env`

| Variable | Utilisée par | Exemple (test local) |
|---|---|---|
| `MYSQL_ROOT_PASSWORD` | `db` | `change-me-root` |
| `MYSQL_DATABASE` | `db`, `nextcloud` | `nextcloud` |
| `MYSQL_USER` | `db`, `nextcloud` | `nextcloud` |
| `MYSQL_PASSWORD` | `db`, `nextcloud` | `change-me-db` |
| `NEXTCLOUD_ADMIN_USER` | `nextcloud` | `admin` |
| `NEXTCLOUD_ADMIN_PASSWORD` | `nextcloud` | `change-me-admin` |
| `REDIS_HOST_PASSWORD` | `redis`, `nextcloud` | `change-me-redis` |
| `NEXTCLOUD_DOMAIN` | `nextcloud` (domaine public, sans `https://`) | `localhost` |
| `TRUSTED_PROXIES` | `nextcloud` (IP du reverse proxy de l'École) | `127.0.0.1` |
| `HTTP_BIND_ADDR` | `nextcloud` (interface sur laquelle le port est publié) | `127.0.0.1` |
| `HTTP_PORT` | `nextcloud` | `8080` |
| `NFS_SERVER` | volume `nextcloud_data` | `nfs.ecole.example` |
| `NFS_EXPORT_PATH` | volume `nextcloud_data` | `/export/nextcloud` |
| `PHP_UPLOAD_LIMIT` | `nextcloud` | `2G` |

### Groupes Nextcloud

| Identifiant (gid) | Nom affiché |
|---|---|
| `eleves` | Élèves |
| `enseignants` | Enseignants |
| `admin` | admin (créé par Nextcloud à l'installation) |

Les identifiants sont sans accents pour éviter les problèmes dans les URL et les scripts ; les utilisateurs voient le nom affiché.

### Script de configuration

- Fichier : `hooks/post-installation/10-setup.sh`, exécutable.
- Monté par la part 1 : `./hooks/post-installation` → `/docker-entrypoint-hooks.d/post-installation` (mécanisme de l'image officielle, exécuté une seule fois, après la première installation).
- Relançable à la main (il est idempotent) :
  ```sh
  docker compose exec -u www-data nextcloud /docker-entrypoint-hooks.d/post-installation/10-setup.sh
  ```

### Liste blanche des Documents

Types MIME acceptés, tous les autres sont refusés pour tout le monde :

- OOXML : `application/vnd.openxmlformats-officedocument.*`
- ODF : `application/vnd.oasis.opendocument.*`
- PDF : `application/pdf`
- Dossiers : `httpd/unix-directory` (sinon on ne peut plus créer de dossier)

## 4. Tester en local

Pas besoin de NFS ni de reverse proxy : la surcharge de test remplace le NFS par un volume local et publie Nextcloud sur `localhost`.

```sh
cp .env.example .env          # puis remplace les mots de passe
docker compose -f docker-compose.yml -f docker-compose.test.yml up -d
# Nextcloud : http://localhost:8080
bash tests/acceptance.sh      # vérifie tous les critères de fin de l'étape 1
```

Sous Windows, lance les commandes dans Git Bash. Le script de test demande `docker`, `curl` et `jq`.

Pour repartir de zéro (efface toutes les données de test) :

```sh
docker compose -f docker-compose.yml -f docker-compose.test.yml down -v
```

## 5. Quand ta part est finie

1. Ta checklist dans l'issue est cochée.
2. `bash tests/acceptance.sh` passe, ou, si une autre part n'est pas encore mergée, tu indiques dans la PR ce qui reste en attente.
3. Ouvre la PR avec `Closes #<ton issue>` et demande une relecture à une autre personne de l'équipe.
