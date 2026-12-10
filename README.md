# Deploy demo: from `git push` to a live HTTPS site

[![CI/CD](https://github.com/thankzuy/deploy-demo/actions/workflows/ci-cd.yml/badge.svg)](https://github.com/thankzuy/deploy-demo/actions/workflows/ci-cd.yml)

A small web app with a complete, production-style deployment setup. Every push to `main`
is tested, packaged as a Docker image, checked end to end, and deployed to an Ubuntu
server, with an automatic rollback if the new version isn't healthy.

The app itself is deliberately tiny: a visit counter backed by PostgreSQL. The point is
everything around it.

<!-- Uncomment once the server is up: **Live demo:** https://YOUR-DOMAIN -->

## What it shows

| Area | What's included |
|---|---|
| Docker | Multi-stage build, small image, non-root user, built-in health check |
| Docker Compose | App + PostgreSQL, health-based start order, persistent data, log rotation |
| CI/CD | GitHub Actions: lint → unit tests → build → smoke test → publish → deploy |
| Releases | Images tagged by commit, health-checked deploys, automatic rollback |
| Server | Firewall, fail2ban, SSH keys only, automatic security updates |
| Web | Nginx reverse proxy, free auto-renewing HTTPS from Let's Encrypt |
| Operations | Daily database backups kept for 7 days, one-line restore |
| Maintenance | Dependabot keeps dependencies, base image and Actions up to date |

## How it fits together

```mermaid
flowchart LR
    dev[Developer] -->|git push| gh[GitHub]
    gh --> test
    subgraph ci [GitHub Actions]
        direction LR
        test[Lint and<br/>unit tests] --> build[Build image] --> smoke[Smoke test] --> push[Push to<br/>registry] --> deploy[Deploy<br/>over SSH]
    end
    subgraph srv [Ubuntu server]
        direction LR
        nginx[Nginx<br/>HTTPS] --> app[App container] --> db[(PostgreSQL)]
        backup[Daily backup] -.-> db
    end
    visitors[Visitors] -->|HTTPS| nginx
    deploy -->|pull, restart,<br/>check health| app
```

## Project layout

```
app/                     The web app (FastAPI + PostgreSQL)
tests/                   Unit tests (no database needed)
Dockerfile               How the production image is built
compose.yaml             Production setup: app + database
compose.override.yaml    Local-only addition: build from source
scripts/smoke-test.sh    End-to-end check of a built image
deploy/setup-server.sh   One-time server setup
deploy/deploy.sh         Runs on the server: release with automatic rollback
deploy/backup.sh         Runs on the server: daily database backup
deploy/nginx-app.conf    Reverse proxy settings
.github/workflows/       The CI/CD pipeline
```

## Run it locally

You need Docker and `make`; Python isn't required.

```bash
make up       # build and start: http://localhost:8000
make test     # linter and unit tests
make smoke    # build the production image and run the end-to-end check
make down     # stop
```

## Deploy to your own server

You need an Ubuntu 22.04 or 24.04 server (the smallest size from any VPS provider is
enough) and a domain or subdomain whose DNS A record points to the server's IP.

**1. Create the key GitHub Actions deploys with** (on your computer, in this folder):

```bash
ssh-keygen -t ed25519 -f deploy_key -N "" -C "github-actions-deploy"
```

This makes `deploy_key` (private, for GitHub) and `deploy_key.pub` (public, for the
server). Both are in `.gitignore`; never commit them.

**2. Set up the server** (replace the IP, domain and email):

```bash
scp -r deploy root@SERVER_IP:/root/
ssh root@SERVER_IP "bash /root/deploy/setup-server.sh demo.example.com you@example.com '$(cat deploy_key.pub)'"
```

If your provider gives you a user such as `ubuntu` instead of `root`, use that user and
put `sudo` before `bash`.

**3. Add the settings in GitHub** (repository → Settings → Secrets and variables → Actions):

| Name | Kind | Value |
|---|---|---|
| `DEPLOY_HOST` | Secret | The server's IP address |
| `DEPLOY_USER` | Secret | `deploy` |
| `DEPLOY_SSH_KEY` | Secret | The whole contents of `deploy_key` |
| `DEPLOY_KNOWN_HOSTS` | Secret | The output of `ssh-keyscan SERVER_IP` |
| `DEPLOY_ENABLED` | Variable | `true` |

Run `ssh-keyscan` right after creating the server, and with the same IP as
`DEPLOY_HOST`.

**4. Push to `main`.** Follow the run in the Actions tab. When it's green, open your
domain.

## Day-to-day operations

On the server, in `/opt/app`:

| Task | Command |
|---|---|
| See what's running | `docker compose ps` |
| Follow the logs | `docker compose logs -f app` |
| Back up now | `./backup.sh` |
| Restore a backup | `gunzip -c backups/FILE.sql.gz \| docker compose exec -T db psql -U app -d app` |
| Roll back to an earlier version | In GitHub, open that commit's workflow run and choose **Re-run all jobs** |

## Design decisions

- **Images are tagged with their commit** (`sha-1a2b3c4`), so it's always clear what's
  running, and a rollback simply runs an earlier tag.
- **The smoke test uses the real image and the production compose file**, so CI
  catches what unit tests can't: a missing package, a wrong start command, a broken
  health check.
- **The app port is bound to 127.0.0.1.** Ports that Docker publishes bypass the UFW
  firewall, so publishing on all interfaces would expose the app without HTTPS.
- **No long-lived registry password on the server.** Each deploy passes the run's
  short-lived token over SSH and logs out afterwards.
- **The server's SSH host key is pinned** in `DEPLOY_KNOWN_HOSTS`, so CI refuses to
  deploy to a machine pretending to be the server.
- **The health check includes the database**, so a release that can't reach it
  counts as failed and is rolled back.
- **Secrets stay out of git and images.** `.env` is ignored by both git and Docker,
  and the production database password is generated on the server.
- **Logs are rotated**, so they can't slowly fill the disk.

## Security notes

- The `deploy` user can run Docker, which amounts to root access on that server. Its
  private key should exist only in GitHub Secrets.
- Backups are stored on the same server. For real safety, also copy them off the
  server, for example with rclone to S3 or Backblaze B2.

## Possible next steps

- Create the server with Terraform instead of by hand
- Uptime monitoring and alerts (Uptime Kuma, or Prometheus and Grafana)
- A staging environment that deploys from a `staging` branch
- Pin Actions to commit hashes and scan images with Trivy
