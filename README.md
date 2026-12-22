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
stays off, and the `portfolio-db` pod waits until it exists. Pick a
`STUDIO_PASSWORD` of 12 or more characters:
```
DB_PASSWORD=$(openssl rand -hex 24)
cat > .env.portfolio <<EOF
POSTGRES_PASSWORD=$DB_PASSWORD
DATABASE_URL=postgres://portfolio:$DB_PASSWORD@portfolio-db:5432/portfolio
STUDIO_SECRET=$(openssl rand -hex 32)
STUDIO_PASSWORD=<your password>
EOF
kubectl create secret generic portfolio-secrets \
  -n prod \
  --from-env-file=.env.portfolio \
  --dry-run=client -o yaml | kubectl apply -f -
```

keep secrets from being updated
```
kubectl annotate secret portfolio-secrets \
  -n prod \
  argocd.argoproj.io/sync-options=Skip=true
```

Delete `.env.portfolio` afterwards and never commit it. Pods read the secret when
they start, so after changing it run
`kubectl rollout restart deployment/portfolio-website -n prod`. Postgres only
reads `POSTGRES_PASSWORD` the first time it starts, so changing it later also
needs an `ALTER USER`.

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