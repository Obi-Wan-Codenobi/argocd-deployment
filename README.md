# argocd-deployment
Exposing argo server locally:
```
sudo kubectl port-forward --address 0.0.0.0 svc/argocd-server -n argocd 8090:80
```

## Manually defining secrets in cluster:
(The scuffed way)

### dev-api

create secret before deploying
```
kubectl create secret generic dispatcherhq-secrets \
  -n dev-dispatcherhq \
  --from-env-file=.env \
  --dry-run=client -o yaml | kubectl apply -f -
```

keep secrets from being updated
```
kubectl annotate secret dispatcherhq-secrets \
  -n dev-dispatcherhq \
  argocd.argoproj.io/sync-options=Skip=true
```

### portfolio-website

The site runs without this secret, but its studio (link and visitor tracking)
stays off, and the `portfolio-db` pod waits until it exists.

Paste this and type a studio password of 12 or more characters when asked.
Nothing is shown, written to disk or kept in shell history, and it refuses to
replace a secret that already exists:
```
printf 'Studio password: '; read -rs STUDIO_PASSWORD; echo
DB_PASSWORD=$(openssl rand -hex 24)
kubectl create secret generic portfolio-secrets -n prod --from-env-file=<(
  printf 'STUDIO_PASSWORD=%s\n' "$STUDIO_PASSWORD"
  echo "STUDIO_SECRET=$(openssl rand -hex 32)"
  echo "POSTGRES_PASSWORD=$DB_PASSWORD"
  echo "DATABASE_URL=postgres://portfolio:$DB_PASSWORD@portfolio-db:5432/portfolio"
)
unset STUDIO_PASSWORD DB_PASSWORD
```

keep secrets from being updated
```
kubectl annotate secret portfolio-secrets \
  -n prod \
  argocd.argoproj.io/sync-options=Skip=true
```

Pods read the secret when they start, so restart the site after creating or
changing it:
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