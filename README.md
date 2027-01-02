# argocd-deployment

## How apps get into the cluster

`kustom-argocd/apps/root.yaml` and its project are the only things applied by hand, once:

```
sudo kubectl apply -n argocd \
  -f https://raw.githubusercontent.com/Obi-Wan-Codenobi/argocd-deployment/main/kustom-argocd/apps/apps-root-project.yaml \
  -f https://raw.githubusercontent.com/Obi-Wan-Codenobi/argocd-deployment/main/kustom-argocd/apps/root.yaml
```

It creates every Application in any `kustom-*/apps/` folder and keeps them in sync with
`main`. Its project, `apps-root`, lets it create only Applications and AppProjects, and
the `check-apps` workflow fails a PR that puts anything else in an `apps/` folder. To add something to the cluster, merge a new file into an `apps/` folder.
Removing a file makes the root app delete that Application, but not what it runs: no
Application carries the `resources-finalizer.argocd.argoproj.io` finalizer (`check-apps`
rejects it), so its pods, volumes and namespace stay until you delete them. The root app is
in `kustom-argocd/apps/` too, so it manages itself.

Every app running in the cluster has a file here:

| Folder | Apps |
|---|---|
| `kustom-argocd/apps/` | `root` and its project `apps-root`, `argocd` (Argo CD itself, v3.1.8, from the committed `kustom-argocd/install/install.yaml`) |
| `kustom-infrastructure/apps/` | `cert-manager`, `cloud-flare-tunnel`, `reloader` (restarts pods when their vault secret changes) |
| `kustom-vault/apps/` | `openbao`, `external-secrets`, `openbao-config` |
| `kustom-logging/apps/` | `loki`, `alloy`, `grafana`, `logging-config` |
| `kustom-ci-runner/apps/` | `arc-controller`, `arc-runner-set-ci` (DispatcherHQ), `arc-runner-set-claude-mono-repo`, `arc-runner-set-trading-back-testing`, `arc-runner-set-argocd-deployment`, `arc-runner-config`, `arc-listener-refresh` |
| `kustom-dispatcherhq/apps/` | `dev-dispatcherhq-api`, `dispatcherhq-client` |
| `kustom-portfolio-website/apps/` | `portfolio-website-prod` |
| `kustom-databases/apps/` | `databases` (shared Postgres for the portfolio site and trading-back-testing) |
| `kustom-trading-back-testing/apps/` | `trading-back-testing` (trading-back-testing's namespace, vault secret and network policy) |

`argocd` syncs only when you press Sync, so you can read the diff
first. Every other app syncs on its own and retries a failed sync forever (30s, doubling,
at most 10 minutes apart; `check-apps` requires `retry.limit: -1`), so an app that needs a
CRD or a secret from another app catches up once it exists.

### What fixes itself

Nothing below needs `kubectl`:

| Failure | What recovers it |
|---|---|
| An app fails to sync (missing CRD, namespace, webhook not ready) | Argo retries forever, at most 10 minutes apart |
| A new namespace's SecretStore says the vault role does not allow it | The `openbao-config` CronJob re-applies roles and policies every 5 minutes, besides the PostSync job on each change |
| The vault was unreachable when `openbao-config` ran | The job exits non-zero and retries; the CronJob runs again within 5 minutes |
| A vault value is added or changed | ExternalSecrets re-read the vault every 5 minutes; SecretStores re-check the vault every minute |
| A pod started before its secret existed or changed | Reloader restarts `portfolio-website`, `dispatcherhq-api` and `grafana` when their Secret is created or changes. When Reloader itself restarts, it restarts them all once, in case it missed a change |
| A database password changes in the vault, or Postgres starts late | The `postgres-setup` CronJob creates or updates roles, databases and passwords every 5 minutes |
| A resource or Application is removed from git | Argo prunes it, except in `openbao` (prune off to protect the vault) and `argocd` (manual) |
| A sync hook cannot finish (for example its Secret is missing) | Every hook Job has `activeDeadlineSeconds`, so it fails, the sync ends and Argo retries; the database setup is not a hook at all |

Public traffic arrives only through the Cloudflare tunnel (the `cloud-flare-tunnel` app).

Secrets never go here. They go in the vault, and each app's `vault.yaml` pulls them in.

### Isolation

- Each app reads only its own namespace's vault path (`kv/ns/<namespace>/`), read-only,
  through External Secrets. No app can write to the vault or read another app's path.
- Only `external-secrets`, `cloudflare-tunnel`, `agents`, `agents-lowtrust` and `openbao`
  itself can reach the vault (`kustom-vault/config/networkpolicy.yaml`).
- App namespaces (`prod`, `prod-dispatcherhq`, `dev-dispatcherhq`, `logging`, `trading-back-testing`) accept
  traffic only from themselves and the tunnel. An app that must call another
  namespace needs that namespace added to the target's `networkpolicy.yaml`.
- The shared Postgres in `databases` accepts port 5432 only from the portfolio pods in `prod`,
  pods labelled `postgres-client=trading-back-testing` in `trading-back-testing`, and its own setup and backup
  jobs. Each app has its own login and database ([kustom-databases](kustom-databases/README.md)).
- CI runners get no Kubernetes token and reach only DNS and the internet: not the vault,
  the cluster API or the home network.

## To do

This repo is public. Never commit a secret, a filled-in `.env` file or a database
dump here.

### Set up the vault (OpenBao)

Details in [kustom-vault](kustom-vault/README.md). Run the `kubectl` steps on the
server.

- [ ] Apply the root app once (see above). It takes over the three vault apps.
- [x] In Cloudflare Zero Trust, add an Access application for `vault.kadesingleton.com`
      that allows only your email.
- [x] Create the unseal key, copy it somewhere offline, then delete the local file:
      `kubectl create namespace openbao`, then
      `head -c 32 /dev/urandom > key && kubectl -n openbao create secret generic openbao-unseal-key --from-file=key=./key`.
- [x] Install `kustom-vault/apps/openbao-app.yaml` and
      `kustom-vault/apps/external-secrets-app.yaml`.
- [x] Initialise: `kubectl -n openbao exec -it openbao-0 -- bao operator init`. Save the
      recovery keys and root token in your password manager.
- [x] `kubectl -n openbao create secret generic openbao-bootstrap-token --from-literal=token=<root token>`
- [x] Install `kustom-vault/apps/openbao-config-app.yaml`. When
      `kubectl -n openbao get jobs` shows the bootstrap job complete, delete the
      token: `kubectl -n openbao delete secret openbao-bootstrap-token`.
- [x] Sign in at https://vault.kadesingleton.com with the root token. Add
      `kv/ns/dev-dispatcherhq/dispatcherhq-secrets` with the same keys as today's
      manual `dispatcherhq-secrets` Secret.
- [x] Delete each old manual Secret once its vault copy exists, so External Secrets
      can own it: `kubectl -n dev-dispatcherhq delete secret dispatcherhq-secrets`.
      Then check that `kubectl -n dev-dispatcherhq get externalsecret` shows `SecretSynced`.
- [x] Back up the unseal key offline.
- [ ] Back up the `openbao` data volume. Losing it loses every secret.
- [ ] Optional, for agents: write `kv/catalog` (alias: description, no values) and put
      low-trust agent secrets under `kv/sa/agents-lowtrust/<serviceaccount>/`.

### Set up logging (Loki, Alloy, Grafana)

Details in [kustom-logging](kustom-logging/README.md). Needs the vault first.

- [ ] In the vault, add `kv/ns/logging/grafana-admin` with keys `admin-user` and
      `admin-password`.
- [ ] In Cloudflare Zero Trust, add an Access application for
      `grafana.kadesingleton.com` that allows only your email.
- [ ] Create an Access service token named `dispatcherhq-logs`, and save its client ID
      and secret. Add an Access application for `logs.kadesingleton.com` with one
      policy: action **Service Auth**, include that service token.
- [ ] Check that `grafana` and `logs` have DNS records pointing at the tunnel.
- [ ] Nothing to paste: the root app creates the four logging apps. Grafana stays
      not ready until `kv/ns/logging/grafana-admin` exists, then starts by itself within
      about 5 minutes.
- [ ] Check: `kubectl -n logging get pods` shows loki, grafana and alloy running, and
      https://grafana.kadesingleton.com shows the Platform and Portfolio dashboards
      with data.
- [ ] Ship DispatcherHQ prod logs: in the DispatcherHQ repo add GitHub secrets
      `LOKI_PUSH_URL` (`https://logs.kadesingleton.com/loki/api/v1/push`),
      `CF_ACCESS_CLIENT_ID` and `CF_ACCESS_CLIENT_SECRET`, then merge the
      DispatcherHQ change that adds the Alloy service (from
      `kustom-logging/remote/dispatcherhq-ec2/`).
- [ ] Check: the "DispatcherHQ prod (EC2)" dashboard shows api, webapp and nginx
      lines after the next deploy.

### Security

- [ ] Put Cloudflare Access in front of `argocd.kadesingleton.com` and
      `grafana.kadesingleton.com` too, like the vault: both are admin logins.
- [ ] Turn on "Do not allow bypassing the above settings" for `main` only if a second
      person can approve PRs; you cannot approve your own.
- [ ] Later: TLS between workloads and the vault, and a personal vault login instead of
      the root token.

### CI runners

- [x] Before applying the root app, put the runner's GitHub token in the vault: path
      `ns/arc-runners/github-token`, key `github_token`, value the same fine-grained token
      the runner uses today. The root app replaces the runner app's settings with the
      git version, which reads the token from the vault instead.
- [x] Add `claude-mono-repo` to the token's repository access (Administration read and
      write). It is the same token, so the vault value does not change.
- [ ] Check `kubectl -n arc-runners get externalsecret` shows `SecretSynced` and
      `kubectl -n arc-runners get autoscalingrunnersets` lists one set per repo, then run a
      CI job in each repo. The runner sets sync on their own. The runners only reach the
      internet, so a job that needs something on the home network fails.
- [ ] Add a repo: copy `kustom-ci-runner/apps/arc-runner-set-claude-mono-repo.yaml`, change
      the name, `releaseName` (`ci-<repo>`, unique, at most 45 characters) and
      `githubConfigUrl`, make sure the token covers the repo, and set the repo variable
      `CI_RUNNER` to that `releaseName`. The release name is the runner set's name and its
      label, so two sets sharing one overwrite each other.
- [ ] Press Sync on `argocd` after reading its diff. It should show no changes to the
      running pods.
- [ ] Later: a Discord alert when a CI job has been queued for more than 15 minutes (a small
      CronJob that posts to the existing webhook), so stuck runners are noticed quickly.
- [ ] Later: resource monitoring and alerting for the server (CPU, memory, swap, disk, pod
      restarts, pods stuck Pending), with dashboards in Grafana and alerts to Discord.

Rotating the runner's GitHub token: store the new token in the vault as a new version and
nothing else. Stray spaces or a line break around the pasted value are trimmed when the
token is copied into the cluster; untrimmed, Go rejects the header and every runner set stops. The secret syncs within 5 minutes, and `arc-listener-refresh` nudges every
listener every 5 minutes so the runner controller rewrites its copy of the token and restarts
it. The controller does not watch secrets, so without the nudge a rotated token leaves the
listeners on the old one for hours. The nudge can only get, list and patch
`autoscalinglisteners` in `arc-systems`; it cannot read any secret.

- [x] Allow 2 runners: change `maxRunners` in `kustom-ci-runner/apps/arc-runner-set-ci.yaml`,
      merge. Run two jobs at once and check `kubectl top nodes`
      stays under about 85% memory.
- [ ] At most 2 runners run at once over all repos: each one reserves 1.35 of the 4 CPUs, so a
      third waits as `Pending`. Check `kubectl -n arc-runners get pods` while several repos
      run CI. Changing a CPU request in a runner set or `limitrange.yaml` changes this limit
      (`kustom-ci-runner/tests/test_runner_limit.py`).

### Set up the shared Postgres

Details in [kustom-databases](kustom-databases/README.md). One Postgres server in the
`databases` namespace serves the portfolio site (`portfolio` database, login `portfolio_app`)
and trading-back-testing (`trading_back_testing` database, login `trading_back_testing_app`). Neither login can reach the
other's database. Generate every password with
`openssl rand -base64 24 | tr -d '/+=' | head -c 32` (letters and digits only, so it is safe
inside a URL) and never reuse one. Run the `kubectl` steps on the server.

- [ ] Before merging, add these in the vault UI (https://vault.kadesingleton.com):
  - [ ] `kv/ns/databases/postgres-admin`, key `POSTGRES_PASSWORD`: the `pgadmin` superuser
        password. Only the database's setup and backup jobs use it; no app gets it.
  - [ ] `kv/ns/databases/app-passwords`, keys `PORTFOLIO_APP_PASSWORD` and
        `TRADING_BACK_TESTING_APP_PASSWORD` (a new password each).
  - [ ] `kv/ns/prod/portfolio-secrets`, key `DATABASE_URL`:
        `postgres://portfolio_app:<PORTFOLIO_APP_PASSWORD>@postgres.databases.svc.cluster.local:5432/portfolio`
        (alongside `STUDIO_PASSWORD` and `STUDIO_SECRET`; `POSTGRES_PASSWORD` is no longer
        used, delete it if present).
  - [ ] `kv/ns/trading-back-testing/trading-back-testing-secrets`, key `DB_PASS`: the same value as `TRADING_BACK_TESTING_APP_PASSWORD`.
        The other `DB_*` settings come from the ExternalSecret.

  Each app password is entered twice on purpose: an app can read only its own namespace's
  path, never `kv/ns/databases/`.
- [ ] Merge the PR. Nothing to paste: the root app creates `databases` and `trading-back-testing`, and
      `openbao-config` re-runs to let both namespaces read their vault paths. Argo also prunes
      the old `portfolio-db` StatefulSet and Service from `prod`.
- [ ] Check the pods and secrets:
      `kubectl -n databases get pods,pvc,externalsecret` shows `postgres-0` ready, both PVCs
      bound and both ExternalSecrets `SecretSynced`;
      the latest `postgres-setup-*` job (`kubectl -n databases get jobs`) logs "database setup complete";
      `kubectl -n trading-back-testing get externalsecret` and `kubectl -n prod get externalsecret` show
      `SecretSynced`. A new namespace can show the role as not allowed for up to 5 minutes,
      until the `openbao-config` CronJob runs; its jobs end with "OpenBao configured".
- [ ] Check the isolation. The first command must print `trading_back_testing_app`, the second must fail with
      "pg_hba.conf rejects connection":
  ```
  A=$(kubectl -n databases get secret postgres-app-passwords -o jsonpath='{.data.TRADING_BACK_TESTING_APP_PASSWORD}' | base64 -d)
  kubectl -n databases run pgtest --rm -it --restart=Never --image=postgres:16.16-alpine3.25 --labels=app=postgres-setup \
    --env=PGPASSWORD="$A" -- psql -h postgres -U trading_back_testing_app -d trading_back_testing -c 'select current_user'
  kubectl -n databases run pgtest --rm -it --restart=Never --image=postgres:16.16-alpine3.25 --labels=app=postgres-setup \
    --env=PGPASSWORD="$A" -- psql -h postgres -U trading_back_testing_app -d portfolio -c 'select 1'
  ```
  Repeat with `portfolio_app` / `PORTFOLIO_APP_PASSWORD` against `trading_back_testing`.
- [ ] Check the NetworkPolicy is enforced: from the `default` namespace,
      `kubectl run np --rm -it --restart=Never --image=postgres:16.16-alpine3.25 -- pg_isready -h postgres.databases -t 5`
      must report "no response". If it answers "accepting connections", the cluster ignores
      NetworkPolicy and only the logins and pg_hba protect the database; tell Claude.
- [ ] Open https://kadesingleton.com/studio and check pages and links still record.
      Reloader restarts the site by itself once `portfolio-secrets` has the new `DATABASE_URL`.
- [ ] Delete the old database's volume (it held nothing to keep; Argo does not delete
      volumes): `kubectl -n prod delete pvc data-portfolio-db-0`.
- [ ] Pick somewhere off the machine for database backups, then turn them back on: uncomment
      `backup.yaml` and the `postgres-backup` ConfigMap in
      `kustom-databases/server/kustomization.yaml`.

Trade-offs: both apps share one server's CPU, memory, disk and connection limit, and the admin
password exposes both, so treat `kv/ns/databases/postgres-admin` as the crown jewel. Traffic
inside the cluster is not encrypted (`sslmode=disable`).

### Turn on the portfolio studio

Secrets now come from OpenBao ([kustom-vault](kustom-vault/README.md)).

- [ ] Choose a studio password of 12 or more characters and save it in a password
      manager.
- [ ] Add `kv/ns/prod/portfolio-secrets` in the vault UI with `STUDIO_PASSWORD`,
      `STUDIO_SECRET` and `DATABASE_URL` (see "Set up the shared Postgres").
- [ ] Check that `kubectl describe secret portfolio-secrets -n prod` lists
      `DATABASE_URL`, `STUDIO_PASSWORD` and `STUDIO_SECRET`.
- [ ] Check that `kubectl -n databases get pods,pvc` shows `postgres-0` ready and its
      volume bound.
- [ ] Sign in at https://kadesingleton.com/studio.
- [ ] In a private window, open a few pages, then look for that visit in the studio.
- [ ] Create a link in the studio, click it, and check that the click is counted.

### Turn on the recruiter view

- [ ] In Cloudflare DNS, add a record for `recruit.kadesingleton.com` pointing at the
      tunnel (CNAME to `<tunnel id>.cfargotunnel.com`, proxied). Do not put
      Cloudflare Access on it: the page is public.
- [ ] Give Claude your updated resume. The recruiter page and its PDF are built
      from the site's resume data, so the new resume replaces the old jobs, projects
      and skills.
- [ ] Replace the placeholders in `website/src/lib/recruiter.ts` in
      portfolio-website before it merges. They would show on a public page:
  - [ ] Name: currently "Kade Singleton" (a guess from the domain). Jaxon or Kade?
  - [ ] Email: currently `placeholder@example.com`.
  - [ ] LinkedIn: currently `https://www.linkedin.com/in/placeholder`.
  - [ ] Education: currently "Texas A&M University, B.S. Computer Science, 20XX".
        Give the real degree name and graduation year.
  - [ ] Employer names: jobs show only title, location and dates. Add company names
        if you want them shown.
- [ ] After both merge, check that https://recruit.kadesingleton.com shows the
      resume and that "Download resume" returns the PDF.

### Later

- [ ] Copy the nightly database dumps off the machine (they only live on the cluster disk).
- [ ] Decide whether visitors from the EU need a consent prompt before
      fingerprinting.
- [ ] Move to a hosted Postgres on AWS, if the cluster one stops being enough.

Exposing argo server locally:
```
sudo kubectl port-forward --address 0.0.0.0 svc/argocd-server -n argocd 8090:80
```

## Secrets

Everything except the tunnel token comes from OpenBao. See `kustom-vault/README.md` for the
layout, how to add a secret and how agents read them. Put values in the vault UI at
https://vault.kadesingleton.com; the `ExternalSecret` in each overlay syncs them into the
namespace.

After changing a value, the `ExternalSecret` picks it up within its `refreshInterval` (5m),
and Reloader restarts the pods that use it. Optional, to skip the wait:

    kubectl annotate externalsecret <name> -n <ns> force-sync=$(date +%s) --overwrite

A new workload that reads a vault Secret: add the annotation
`reloader.stakater.com/auto: "true"` to its Deployment, and its namespace to `reloader.namespaces`
in `kustom-infrastructure/apps/reloader.yaml` (Reloader may only see the namespaces listed there).

### portfolio-website notes

Pods read the secret when they start; Reloader restarts them when `portfolio-secrets` changes.

The database is the shared Postgres in the `databases` namespace
([kustom-databases](kustom-databases/README.md)). The site connects as `portfolio_app` with
the `DATABASE_URL` from the vault. Backups are paused until there is somewhere off the
machine to keep them (see `kustom-databases/server/kustomization.yaml`).

To move to a hosted Postgres later, restore a dump there and change `DATABASE_URL`; the site
restarts by itself.

## Manual bootstrap secrets

### cloudflare-tunnel

Create secret before deploying:
```
kubectl create secret generic cloudflare-tunnel-credentials \
  -n cloudflare-tunnel \
  --from-literal=TUNNEL_TOKEN="CF_TUNNEL_TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -
```

Keep secret from being updated by ArgoCD:
```
kubectl annotate secret cloudflare-tunnel-credentials \
  -n cloudflare-tunnel \
  argocd.argoproj.io/sync-options=Skip=true
```
