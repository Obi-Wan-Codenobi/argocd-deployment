# argocd-deployment
Exposing argo server locally:
```
sudo kubectl port-forward --address 0.0.0.0 svc/argocd-server -n argocd 8090:80
```

## Secrets

Everything except the tunnel token comes from OpenBao. See `kustom-vault/README.md` for the
layout, how to add a secret and how agents read them. Put values in the vault UI at
https://vault.kadesingleton.com; the `ExternalSecret` in each overlay syncs them into the
namespace.

### portfolio-website notes

Pods read the secret when they start, so restart after changing a value:
```
kubectl rollout restart deployment/portfolio-website -n prod
```

Postgres only reads `POSTGRES_PASSWORD` the first time it starts, so changing it
later also needs an `ALTER USER`.

Nothing backs the database up. To take a copy:
```
kubectl exec -n prod portfolio-db-0 -- pg_dump -U portfolio portfolio > portfolio.sql
```

To move to a hosted Postgres later, load that copy there, change `DATABASE_URL`,
restart the site and drop `database.yaml`.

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