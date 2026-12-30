#!/bin/sh
set -eu

export BAO_ADDR=http://openbao.openbao.svc.cluster.local:8200

tries=0
until bao status >/dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -ge 30 ]; then
    echo "OpenBao is not initialised, is sealed or cannot be reached after 60s; nothing to configure yet"
    exit 0
  fi
  sleep 2
done

if [ -n "${BOOTSTRAP_TOKEN:-}" ]; then
  BAO_TOKEN="$BOOTSTRAP_TOKEN"
else
  jwt=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
  if ! BAO_TOKEN=$(bao write -field=token auth/kubernetes/login role=bootstrap jwt="$jwt" 2>/dev/null); then
    echo "No bootstrap token and the bootstrap role does not exist yet; nothing to configure"
    exit 0
  fi
fi
export BAO_TOKEN

bao secrets list | grep -q '^kv/' || bao secrets enable -path=kv -version=2 kv
bao auth list | grep -q '^kubernetes/' || bao auth enable kubernetes

bao write auth/kubernetes/config \
  kubernetes_host="https://${KUBERNETES_SERVICE_HOST}:${KUBERNETES_SERVICE_PORT}"

accessor=$(bao read -field=accessor sys/auth/kubernetes)

for file in /policies/*.hcl; do
  name=$(basename "$file" .hcl)
  sed "s/__K8S_ACCESSOR__/$accessor/g" "$file" | bao policy write "$name" -
done

grep -v '^#' /config/roles.txt | while read -r name namespaces accounts policies; do
  [ -n "$name" ] || continue
  bao write "auth/kubernetes/role/$name" \
    bound_service_account_names="$accounts" \
    bound_service_account_namespaces="$namespaces" \
    token_policies="$policies" \
    token_ttl=1h </dev/null
done

echo "OpenBao configured"
