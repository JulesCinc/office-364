# office-364

Collaborative workspace for a school project → self-hosted Nextcloud (with OnlyOffice) + Nextcloud as identity provider.

## Overview

The goal of this project is to give the school a self-hosted, collaborative office suite, as an alternative to proprietary cloud offerings. It runs on a server owned by the school, so the data stays at the school, and it is reachable from outside the school through the school's reverse proxy.

- **Nextcloud**: storage, sharing and collaboration hub for documents.
- **OnlyOffice**: online editing of documents, spreadsheets and presentations, integrated into Nextcloud.
- **Nextcloud as identity provider**: Nextcloud manages the users and groups of the school (students, teachers, administrators) and acts as the identity provider (e.g. via OpenID Connect) for the other services.

Only office documents are accepted (OOXML and ODF formats editable by OnlyOffice, plus PDF).

## Architecture

```mermaid
flowchart TB
    users["Students / teachers<br/>(browser, inside or outside the school)"]
    proxy["School reverse proxy<br/>(managed by school IT)<br/><i>public domain name + TLS</i><br/><i>existing, not part of this repo</i>"]
    nfs[("School NFS server<br/><i>existing, not part of this repo</i>")]

    subgraph server["School server (Linux + Docker)"]
        nextcloud["Nextcloud (apache)<br/>files · sharing · IdP"]
        mariadb[("MariaDB<br/>metadata")]
        redis[("Redis<br/>cache · locks")]
        onlyoffice["OnlyOffice Document Server"]
    end

    users -- HTTPS --> proxy
    proxy -- HTTP --> nextcloud
    nextcloud --> mariadb
    nextcloud --> redis
    nextcloud -. "document editing (later)" .-> onlyoffice
    nextcloud -- "NFS (user files only)" --> nfs
```

- **Nextcloud**: official `nextcloud` Docker image (Apache variant).
- **MariaDB**: stores Nextcloud metadata (users, groups, file index, shares, versions). It runs on the local disk of the server, not on NFS.
- **Redis**: memory cache and transactional file locking, needed when several people edit the same document.
- **NFS**: the existing school NFS share holds the Nextcloud data directory (user files). Access rights are enforced by Nextcloud; the NFS export is restricted to the Nextcloud server.
- **Reverse proxy**: the school's existing reverse proxy provides the public domain name and HTTPS. Nextcloud only exposes HTTP to it.

## Documentation

All project documentation lives in [GitHub Issues](https://github.com/JulesCinc/office-364/issues):

- 📌 [Glossary](https://github.com/JulesCinc/office-364/issues/1): the project's domain vocabulary
- Architecture decisions (label [`adr`](https://github.com/JulesCinc/office-364/issues?q=label%3Aadr)):
  - [ADR-0001](https://github.com/JulesCinc/office-364/issues/2): MariaDB as Nextcloud database
  - [ADR-0002](https://github.com/JulesCinc/office-364/issues/3): official Nextcloud image rather than Nextcloud AIO
  - [ADR-0003](https://github.com/JulesCinc/office-364/issues/4): hosted on a school server, reachable from the Internet via the school reverse proxy
  - [ADR-0004](https://github.com/JulesCinc/office-364/issues/5): primary storage on the school NFS share rather than S3
- Prerequisites to obtain from the school IT (label [`prerequis`](https://github.com/JulesCinc/office-364/issues?q=label%3Aprerequis)):
  - [#6](https://github.com/JulesCinc/office-364/issues/6): NFS export restricted to the Nextcloud server
  - [#7](https://github.com/JulesCinc/office-364/issues/7): reverse proxy and public domain name

## Roadmap

1. ✅ [Step 1](https://github.com/JulesCinc/office-364/issues/8): deploy Nextcloud with MariaDB and Redis on the school server
2. ✅ [Step 2](https://github.com/JulesCinc/office-364/issues/23): add the OnlyOffice Document Server and its Nextcloud connector
3. ✅ [Step 3](https://github.com/JulesCinc/office-364/issues/25): configure Nextcloud as identity provider (OpenID Connect)

## Déploiement (étape 1)

Prérequis : Linux avec Docker (+ plugin Compose), `git`, `curl`, `jq`. Pour le NFS : `nfs-common`.

```bash
git clone https://github.com/JulesCinc/office-364.git && cd office-364
scripts/init-env.sh <ip-ou-domaine>   # crée .env avec des secrets aléatoires (voir .env.example)
scripts/prepare-data.sh                # dossier local des Documents, propriétaire UID 33
docker compose up -d
```

Première connexion : `http://<ip-ou-domaine>:8080`, compte `NEXTCLOUD_ADMIN_USER` / `NEXTCLOUD_ADMIN_PASSWORD` de `.env`.
Au démarrage, `scripts/configure.sh` (idempotent) crée les groupes `Élèves`, `Enseignants`, `admin`, active Redis (cache + verrous), le cron
et la règle *Files access control* qui n'accepte que les Documents (OOXML, ODF, PDF). L'Administrateur crée ensuite les comptes
(*Utilisateurs* ou `docker compose exec -u www-data nextcloud php occ user:add --group="Élèves" <id>`).

Mise à jour : changer `NEXTCLOUD_VERSION` (une version majeure à la fois), puis `docker compose pull && docker compose up -d`.

### Sans NFS ni reverse proxy (par défaut, en attendant #6 et #7)

Les Documents sont dans un dossier local (`DATA_FS_DEVICE`) et Nextcloud répond en HTTP sur `NEXTCLOUD_BIND:NEXTCLOUD_PORT`.

### Passage au NFS (#6) et au reverse proxy (#7)

1. Dans `.env` : `DATA_FS_TYPE=nfs`, `DATA_FS_OPTS=addr=<serveur NFS>,rw,nfsvers=4`, `DATA_FS_DEVICE=:/<export>`.
2. Copier les données : `docker compose down`, `rsync -a /srv/office-364/data/ <point de montage NFS>/` (UID/GID 33 conservés), puis `docker volume rm office364_nextcloud_data` (les options d'un volume ne changent pas après création).
3. Dans `.env` : `NEXTCLOUD_TRUSTED_DOMAINS=<domaine public>`, `TRUSTED_PROXIES=<ip du proxy>`, `OVERWRITEPROTOCOL=https`, `OVERWRITECLIURL=https://<domaine public>`, `NEXTCLOUD_BIND=<interface joignable par le proxy>` ; pare-feu : port ouvert au seul proxy.
4. `docker compose up -d` : le script de configuration réapplique les domaines de confiance.
5. Contrôle manuel : *Administration > Vue d'ensemble* sans avertissement de proxy, accès externe en HTTPS, port injoignable hors du proxy, fichiers visibles sur l'export avec l'UID 33.

## OnlyOffice (étape 2)

Le Document Server tourne dans le service `onlyoffice` (port `ONLYOFFICE_PORT`, 8081 par défaut), protégé par un secret JWT (`ONLYOFFICE_JWT_SECRET`).
Le hook `scripts/configure.sh` installe le connecteur Nextcloud et le configure par `occ` (URL publique vue par le navigateur, URL internes `http://onlyoffice/` et `http://nextcloud/`).
Mise à jour d'un `.env` existant : `scripts/init-env.sh <ip-ou-domaine>` ajoute les variables manquantes sans toucher aux autres, puis `docker compose up -d`.
Avec le reverse proxy (#7) : donner un nom de domaine (ou chemin) HTTPS à OnlyOffice, le mettre dans `ONLYOFFICE_PUBLIC_URL`, et laisser passer les WebSockets.
Machine : prévoir au moins 6 Go de RAM.

## Fournisseur d'identité OpenID Connect (étape 3)

L'app Nextcloud `oidc` est installée par le hook de configuration. Discovery : `<URL Nextcloud>/index.php/.well-known/openid-configuration`
(l'`issuer` suit `OVERWRITECLIURL`, donc passera en HTTPS avec le reverse proxy #7). Un client de test confidentiel est créé une seule fois
(`OIDC_TEST_CLIENT_ID`, `OIDC_TEST_CLIENT_SECRET`, `OIDC_TEST_REDIRECT_URI` dans `.env`). Pour brancher un vrai service :
`docker compose exec -u www-data nextcloud php occ oidc:create "<nom>" <redirect_uri> --type=confidential` (affiche l'identifiant et le secret).

## Tests

```bash
docker compose stop   # sur une VM de 6 Go : libérer la RAM de la pile principale
tests/acceptance.sh   # pile jetable (port local 18080, volumes vierges, secrets aléatoires), à lancer sur la VM
```

Vérifie les critères de #8 et de l'étape 2 (Document Server, connecteur, configuration d'éditeur signée, conversion d'un `.docx` par OnlyOffice) et de l'étape 3 (discovery OIDC, connexion, code d'autorisation, jetons, `userinfo`) : connexion, groupes, envoi/partage d'un Document, refus des `.jpg`, Redis, persistance après `down`/`up`, idempotence.
Le NFS réel et le reverse proxy ne sont pas testés automatiquement.

## Status

🚧 Work in progress: this repository is being set up as part of the *Intro to Cloud* course.
