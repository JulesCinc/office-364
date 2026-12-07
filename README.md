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
- **cron**: a second container from the Nextcloud image that runs Nextcloud's background jobs every 5 minutes.
- **NFS**: the existing school NFS share holds the Nextcloud data directory (user files). Access rights are enforced by Nextcloud; the NFS export is restricted to the Nextcloud server.
- **Reverse proxy**: the school's existing reverse proxy provides the public domain name and HTTPS. Nextcloud only exposes HTTP to it.

## Deployment

### Prerequisites

- A Linux server of the school with Docker Engine and Docker Compose v2.24.4 or later (`docker compose version`).
- The answers of the school IT to [#6](https://github.com/JulesCinc/office-364/issues/6) (NFS export) and [#7](https://github.com/JulesCinc/office-364/issues/7) (reverse proxy and public domain name).
- Outbound HTTPS from the server to `apps.nextcloud.com` and `github.com`: the setup script installs the *Files access control* app from the Nextcloud App Store.

### 1. Fill in `.env`

```sh
git clone https://github.com/JulesCinc/office-364.git
cd office-364
cp .env.example .env
```

Edit `.env`. Every variable is commented in `.env.example`.

- Replace every `change-me-…` password with a long random one, for example `openssl rand -base64 24`.
- `NEXTCLOUD_DOMAIN`: the public domain name from #7, without `https://`.
- `TRUSTED_PROXIES`: the IP address of the school reverse proxy.
- `HTTP_BIND_ADDR` and `HTTP_PORT`: the interface and port the reverse proxy uses to reach the server. Never publish on `0.0.0.0` without a firewall.
- `NFS_SERVER` and `NFS_EXPORT_PATH`: the NFS export from #6. It must belong to UID/GID 33 (`www-data`) on the NFS side.

`.env` is ignored by git: never commit it.

### 2. Start the service

```sh
docker compose up -d
docker compose logs -f nextcloud    # wait for "Finished executing the script"
```

On first start, Nextcloud installs itself with the administrator account from `.env`, then runs the setup script [`hooks/post-installation/10-setup.sh`](hooks/post-installation/10-setup.sh). This script:

- uses Redis for the distributed cache and file locking, and APCu for the local cache;
- switches background jobs to cron mode and schedules heavy jobs at night;
- creates the groups `eleves` (*Élèves*) and `enseignants` (*Enseignants*); `admin` already exists;
- disables Photos and the example files given to new accounts;
- installs *Files access control* and creates a global rule that blocks every file that is not a Document (OOXML, ODF, PDF) or a folder, for every user, administrators included.

The script is idempotent. If it failed (for example, if the App Store was unreachable), fix the cause and run it again:

```sh
docker compose exec -u www-data nextcloud /docker-entrypoint-hooks.d/post-installation/10-setup.sh
```

Each line prints `[ok]` (already done) or `[fait]` (done now).

### 3. First login and accounts

Log in at `https://<NEXTCLOUD_DOMAIN>` with `NEXTCLOUD_ADMIN_USER` / `NEXTCLOUD_ADMIN_PASSWORD`, then change the password in the personal settings. The password in `.env` is only used for the first installation and by the setup script when it is run again.

Self-registration is not possible: the administrator creates the accounts of the students and teachers, either in *Administration > Accounts* or on the command line:

```sh
docker compose exec -u www-data nextcloud php occ user:add --display-name "Jeanne Martin" --group eleves jeanne.martin
docker compose exec -u www-data nextcloud php occ user:add --display-name "Paul Durand" --group enseignants paul.durand
```

An administrator can also be a teacher: add the account to both `admin` and `enseignants`.

### 4. Manual checks in production

The automated test runs without NFS or reverse proxy, so check these on the school server:

- [ ] *Administration > Overview* shows no error and no warning about the reverse proxy or trusted proxies. The HSTS header warning is fixed on the reverse proxy, not in Nextcloud.
- [ ] `https://<NEXTCLOUD_DOMAIN>` works from outside the school, with a valid certificate.
- [ ] The HTTP port of the server cannot be reached without going through the reverse proxy (for example, `curl http://<server>:<HTTP_PORT>` from another machine fails).
- [ ] A Document sent by a user appears on the NFS export, owned by UID 33: `ls -ln <export>/<user>/files`.
- [ ] Sending a `.jpg` is refused.

### Updating Nextcloud

The image version is pinned to a major version (`nextcloud:34-apache` in `docker-compose.yml`). To update:

1. Back up the database and the data directory.
2. Raise the major version by **one** (Nextcloud cannot skip major versions), in both the `nextcloud` and `cron` services.
3. Run `docker compose pull && docker compose up -d`, then follow `docker compose logs -f nextcloud` until the upgrade is done.
4. Run the acceptance test on a workstation with the new version before updating production.

Minor updates of the same major version only need `docker compose pull && docker compose up -d`.

## Tests

`tests/acceptance.sh` checks the completion criteria of step 1 on a throwaway stack: login, groups, accounts, upload and sharing of Documents, refusal of other files, database and locking checks, persistence after a restart, and idempotence of the setup script. It uses [`docker-compose.test.yml`](docker-compose.test.yml), which replaces the NFS volume with a local one and publishes Nextcloud on `http://localhost:8080`. It needs Docker, `curl` and `bash` (Git Bash on Windows); `jq` is optional.

```sh
cp .env.example .env        # then replace the passwords
bash tests/acceptance.sh    # about 3 minutes; removes the test stack at the end
```

Useful variables: `TEST_HTTP_PORT=18080` if port 8080 is already in use, `ACCEPTANCE_KEEP=1` to keep the stack for debugging.

If an antivirus or a proxy inspects HTTPS traffic (for example Norton Web Shield), the container does not trust its certificate. It then cannot download *Files access control*, and the whitelist checks fail. Turn off HTTPS scanning for Docker, or run the test on another network.

See [CONTRIBUTING.md](CONTRIBUTING.md) for the team rules and the shared contract (service, volume and variable names).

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

1. [Step 1](https://github.com/JulesCinc/office-364/issues/8): deploy Nextcloud with MariaDB and Redis on the school server
2. Add the OnlyOffice Document Server and its Nextcloud connector
3. Configure Nextcloud as identity provider (OpenID Connect)

## Status

🚧 Work in progress, as part of the *Intro to Cloud* course. Step 1 is implemented and passes its acceptance test locally. It still has to be deployed on the school server once #6 and #7 are answered.
