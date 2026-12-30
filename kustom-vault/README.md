# kustom-vault

Secrets live in OpenBao (self-hosted, free). Workloads get them through External Secrets.
Nothing secret is committed here: every file in this folder is safe in a public repo.

## Parts

| File | What it does |
|---|---|
| `apps/openbao-app.yaml` | Argo Application: OpenBao server (UI on, 2Gi volume, auto-unseal from a static key) |
| `apps/external-secrets-app.yaml` | Argo Application: External Secrets Operator |
| `apps/openbao-config-app.yaml` | Argo Application: the `config/` folder (policies, roles, bootstrap job) |
| `config/` | A PostSync job that idempotently enables `kv`, Kubernetes auth, policies and roles |

The root app (`kustom-argocd/apps/root.yaml`) creates the three Applications from `apps/`. Keep comments out of `values`.
The cloudflared route `vault.kadesingleton.com` exposes the UI only. The API stays inside the cluster.

## Secret layout (the path is the alias)

- `kv/ns/<namespace>/<name>`: secrets for one Kubernetes namespace. A workload can only read
  its own namespace, because the policy is templated on the caller's ServiceAccount namespace.
  Example: `kv/ns/prod/portfolio-secrets` becomes the `portfolio-secrets` Secret in `prod`.
- `kv/shared/<group>/<name>`: secrets many roles use. Access is granted per group by a policy
  (`shared-github` covers `kv/shared/github/*`).
- `kv/sa/<namespace>/<serviceaccount>/<name>`: secrets for one ServiceAccount only, for
  low-trust agents. They cannot list or read anything else, not even the names of shared
  secrets or the catalog. Put what such an agent may use under its own path, including its
  own catalog entry if it needs one.
- `kv/catalog`: one entry of `alias: description` pairs. Agents read it to discover what exists.
  It holds names and descriptions only, never values.

Each secret is one entry holding key/value pairs (for example `STUDIO_PASSWORD`, `DATABASE_URL`).

## How agents and runners use it

Pods in `agents` log in with their ServiceAccount token (Kubernetes auth), so nothing is
stored for them.

```
bao write -field=token auth/kubernetes/login role=agent jwt=@/var/run/secrets/kubernetes.io/serviceaccount/token
bao kv list kv/shared             # names only
bao kv get kv/catalog             # what each alias is for
bao kv get kv/ns/agents/<name>    # a value they are allowed to read
```

CI runners never talk to the vault. The `ci-runner` role only accepts the `vault-reader`
ServiceAccount that External Secrets uses to copy the runner token into `arc-runners`, and
`config/networkpolicy.yaml` only lets `external-secrets`, `cloudflare-tunnel`, `agents`,
`agents-lowtrust` and `openbao` itself reach the vault. A new namespace whose pods log in
directly must be added there too. Agents in the `agents-lowtrust` namespace use
`role=agent-lowtrust` and only see `kv/sa/agents-lowtrust/<their serviceaccount>/`. `BAO_ADDR` is `http://openbao.openbao.svc.cluster.local:8200`.

## Adding things

- A shared database: apps never read `kv/ns/databases/`. Put each app's database password in
  its own namespace path too (see `kustom-databases/README.md`).
- New workload namespace: add it to the `workload` line in `config/roles.txt`, add a
  `vault.yaml` (ServiceAccount `vault-reader`, SecretStore, ExternalSecret) to its overlay.
- New agent or runner group: add a line to `config/roles.txt` with the policies it gets.
- New shared group: add `config/policies/shared-<group>.hcl` and list it in
  `config/kustomization.yaml` and on the roles that need it.

## Manual bootstrap secrets (cannot come from the vault)

- `openbao-unseal-key` in `openbao`: a 32-byte key, keep a copy offline.
- `openbao-bootstrap-token` in `openbao`: the root token, used once, then deleted.
- `cloudflare-tunnel-credentials` in `cloudflare-tunnel`: the tunnel that exposes the vault.

Lose the unseal key or the data volume and the secrets are gone. Back both up.
