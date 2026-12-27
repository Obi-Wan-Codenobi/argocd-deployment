# Logging: Loki, Alloy and Grafana

One place for logs from the home cluster and from DispatcherHQ production on EC2.

```
home cluster pods ──Alloy (DaemonSet)──┐
k8s events ─────────────────────────────┤
                                        ├─> Loki (14 days) ──> Grafana
EC2 docker containers ──Alloy──> logs.kadesingleton.com (Cloudflare Access service token)
```

Everything is in git, so pasting one Application rebuilds it all: Loki, Alloy,
Grafana, the datasource and every dashboard. Grafana keeps no state of its own
(`persistence: false`); its only secret, the admin login, comes from OpenBao.

## Layout

- `logging-app.yaml`: the one Application to paste in the Argo UI. It syncs
  `apps/`.
- `apps/`: one Application per component.
  - `loki.yaml`: single-binary Loki, filesystem storage on a 10Gi volume, 14-day
    retention.
  - `alloy.yaml`: collector. It tails pod logs from `/var/log/pods` and Kubernetes
    events, only for the namespaces in its allowlist.
  - `grafana.yaml`: Grafana, with the Loki datasource and the dashboard sidecar.
  - `logging-config.yaml`: syncs `config/`.
- `config/`: the dashboards (`dashboards/<folder>/*.json`) and the Grafana admin
  ExternalSecret.
- `remote/dispatcherhq-ec2/`: the Alloy config and a compose service for the EC2
  host. These belong in the DispatcherHQ repo; they are kept here as the source.

## Choose which processes are logged

Edit the namespace list in `apps/alloy.yaml`. It appears twice: the `regex` in
`discovery.relabel "pods"` and the `namespaces` list in
`loki.source.kubernetes_events`. Current list: `prod`, `prod-dispatcherhq`,
`dev-dispatcherhq`, `argocd`, `cloudflare-tunnel`, `openbao`, `external-secrets`,
`arc-systems`, `arc-runners`, `logging`.

## Labels

| Label | Cluster | EC2 |
|---|---|---|
| `source` | `k8s` | `ec2` |
| `namespace`, `pod` | yes | no |
| `container` | yes | `api`, `webapp`, `nginx`, `certbot` |
| `app` | from the pod's `app` or `app.kubernetes.io/name` label | `dispatcherhq` |
| `env` | no | `prod` |

Events have `job="kubernetes-events"`.

## Dashboards

| Folder | Dashboard | Shows |
|---|---|---|
| DispatcherHQ | DispatcherHQ prod (EC2) | api, webapp, nginx, certbot; nginx status codes |
| DispatcherHQ | DispatcherHQ on the home cluster | `dev-dispatcherhq`, `prod-dispatcherhq` |
| Portfolio | Portfolio | namespace `prod` |
| Platform | Cluster platform | Argo CD, tunnel, OpenBao, ESO, runners, logging; k8s events |

Each has error and line counts, lines and errors per container, an errors log
panel and a searchable log panel.

To change a dashboard: edit it in Grafana, then **Export → Export as JSON**, paste
it over the file in `config/dashboards/`, keep the same `uid`, and merge. Edits
made only in the UI are lost on the next restart. To add one, drop a JSON file in
a folder and list it in `config/kustomization.yaml`.

## Access

- Grafana: https://grafana.kadesingleton.com, behind Cloudflare Access, then the
  admin login from `kv/ns/logging/grafana-admin`.
- Loki push: https://logs.kadesingleton.com routes only `/loki/api/v1/push`, and
  Cloudflare Access lets through only requests carrying the service token.
  Grafana reads Loki inside the cluster.

## Sizing

Requests about 200m CPU and 512Mi; limits Loki 1Gi, Grafana 512Mi, Alloy 512Mi.
Ingestion is capped at 8MB/s per tenant.
