# kustom-databases

One shared Postgres 16 (`postgres:16.16-alpine3.25`, service
`postgres.databases.svc.cluster.local:5432`) for the portfolio site and trading-back-testing. The root
app creates it from `apps/databases.yaml`; the manifests are in `server/`. Nothing secret is
committed here: every password comes from the vault.

## Parts

| File | What it does |
|---|---|
| `apps/databases.yaml` | Argo Application (`databases`), created by the root app |
| `server/postgres.yaml` | StatefulSet (10Gi volume) and Service. Bootstrap superuser is `pgadmin` |
| `server/config/pg_hba.conf` | The only allowed logins, all scram-sha-256, everything else rejected |
| `server/setup-cronjob.yaml`, `server/config/setup.sh`, `server/config/app.sql` | CronJob every 5 minutes (each run stopped after 4), safe to re-run: creates databases and roles, resets passwords |
| `server/backup.yaml`, `server/config/backup.sh` | Nightly 03:15 UTC `pg_dump -Fc` per database to a separate PVC, newest 7 kept |
| `server/networkpolicy.yaml` | Default deny ingress; port 5432 open only to the pods listed below |
| `server/vault.yaml` | SecretStore and ExternalSecrets for `kv/ns/databases/postgres-admin` and `kv/ns/databases/app-passwords` |
| `tests/isolation.test.sh` | Throwaway Docker Postgres test of pg_hba, roles, privileges and backups (needs docker) |
| `tests/test_networkpolicy.py` | Renders the manifests and checks the NetworkPolicy peers, labels and image pin (needs kubectl and PyYAML) |

The trading-back-testing side is `kustom-trading-back-testing/` (namespace `trading-back-testing`, ExternalSecret `trading-back-testing-secrets`,
same-namespace/tunnel/traefik ingress policy). Its api keeps at most 10 connections and its worker 5.

## Vault entries

| Path | Keys | Read by |
|---|---|---|
| `kv/ns/databases/postgres-admin` | `POSTGRES_PASSWORD` | Postgres, setup Job, backup CronJob |
| `kv/ns/databases/app-passwords` | `PORTFOLIO_APP_PASSWORD`, `TRADING_BACK_TESTING_APP_PASSWORD` | setup Job |
| `kv/ns/prod/portfolio-secrets` | `DATABASE_URL` = `postgres://portfolio_app:<PORTFOLIO_APP_PASSWORD>@postgres.databases.svc.cluster.local:5432/portfolio` (plus `STUDIO_PASSWORD`, `STUDIO_SECRET`) | portfolio site |
| `kv/ns/trading-back-testing/trading-back-testing-secrets` | `DB_PASS` = `<TRADING_BACK_TESTING_APP_PASSWORD>` | trading-back-testing (the ExternalSecret adds `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_NAME`, `DB_SSLMODE`) |

Each app password is written twice on purpose: a namespace can read only its own
`kv/ns/<namespace>/` path, so the apps never see `kv/ns/databases/`.

## How the apps are kept apart

1. Credentials: each app has its own login (`portfolio_app`, `trading_back_testing_app`: no superuser, createdb,
   createrole, replication or bypassrls). The admin password lives only in `databases`, and only
   the setup Job and the backup CronJob use it.
2. `pg_hba.conf`: `portfolio_app` only to `portfolio`, `trading_back_testing_app` only to `trading_back_testing`,
   everything else rejected.
3. Database privileges: `CONNECT` revoked from PUBLIC and granted to the owner; the `public`
   schema is revoked from PUBLIC and owned by the app role; `postgres` and `template1` are closed.
4. NetworkPolicy: port 5432 accepts only pods labelled `app=portfolio-website` in `prod`, pods
   labelled `postgres-client=trading-back-testing` in `trading-back-testing`, and the setup and backup pods
   (`app=postgres-setup`, `app=postgres-backup`) in `databases`. Postgres cannot see a pod's
   identity in `pg_hba`, so this layer limits who may even try a password. The
   trading-back-testing api and worker pods carry that label; its web and sandbox pods must not.

Limits: role and database names are visible to every login (`pg_roles`, `pg_database`); no TLS in
the cluster (`sslmode=disable`); the backup volume sits on the same disk as the data; both apps
share one server's CPU, memory and connection limit.

## Set up (after the vault entries above exist)

1. Merge. The root app creates `databases` and `trading-back-testing`; `openbao-config` re-runs and adds both
   namespaces to the `workload` role.
2. Check `kubectl -n databases get pods,pvc,externalsecret`: `postgres-0` ready, both PVCs
   bound, both ExternalSecrets `SecretSynced`. Within 5 minutes the latest `postgres-setup-*`
   job (`kubectl -n databases get jobs`) logs "database setup complete". `kubectl -n trading-back-testing get externalsecret` shows
   `SecretSynced`.
3. Run the isolation checks in the root README.
4. Nothing to restart: Reloader restarts the portfolio site when `portfolio-secrets` changes.

The setup is a CronJob, not an Argo sync hook, on purpose: a hook whose Secret does not exist
yet waits forever and keeps the `databases` sync running, so Argo never retries. Now a missing
vault entry only means the setup runs fail until you add it; then the ExternalSecrets copy it
within 5 minutes, Postgres starts, and the next setup run creates the roles and databases.

## Rotate a password

App passwords: change the value in both vault paths (`kv/ns/databases/app-passwords` and the
app's own path). Within about 10 minutes the ExternalSecrets copy it, the `postgres-setup`
CronJob sets it on the role and Reloader restarts the portfolio site. The app may fail to log in
for those few minutes.

The `pgadmin` password is set only when the data volume is first created, so changing
`kv/ns/databases/postgres-admin` alone breaks the setup and backup jobs. Change it in Postgres
first (`ALTER ROLE pgadmin PASSWORD ...`), then in the vault.

## Restore

Backups are paused: `backup.yaml` is commented out in `server/kustomization.yaml` until there
is somewhere off the machine to copy dumps to. Once on, dumps are on the `postgres-backups` volume. Start a pod in `databases` with the label
`app=postgres-setup` that mounts the claim, then run
`pg_restore --clean --if-exists --no-owner --role=portfolio_app -d portfolio /backups/<file>.dump`
(or `trading_back_testing` / `trading_back_testing_app`). Copy dumps off the machine now and then.

## Test

```
bash kustom-databases/tests/isolation.test.sh
python3 kustom-databases/tests/test_networkpolicy.py   # needs kubectl and: pip install pyyaml
python3 kustom-ci-runner/tests/test_listener_refresh.py
python3 kustom-trading-back-testing/tests/test_workloads.py
```

The first starts `trading-argocd-pg` (plus a network and volume with that prefix), runs the setup
three times (the third with a rotated password), checks cross-database and privilege isolation
and the backup rotation, then removes everything.
