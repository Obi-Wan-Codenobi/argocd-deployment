#!/bin/sh
set -eu

export BAO_ADDR=http://openbao.openbao.svc.cluster.local:8200

tries=0
while :; do
  status=0
  bao status >/dev/null 2>&1 || status=$?
  [ "$status" -eq 1 ] || break
  tries=$((tries + 1))
  if [ "$tries" -ge 30 ]; then
    echo "OpenBao cannot be reached after 60s" >&2
    exit 1
  fi
  sleep 2
done

if [ "$status" -ne 0 ]; then
  echo "OpenBao is not initialised or is sealed; nothing to configure yet"
  exit 0
fi

if [ -n "${BOOTSTRAP_TOKEN:-}" ]; then
  BAO_TOKEN="$BOOTSTRAP_TOKEN"
else
  jwt=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
  if ! BAO_TOKEN=$(bao write -field=token auth/kubernetes/login role=bootstrap jwt="$jwt" 2>/dev/null); then
    reason=$(bao write -field=token auth/kubernetes/login role=bootstrap jwt="$jwt" 2>&1 >/dev/null || true)
    case "$reason" in
      *"invalid role name"*|*"no handler for route"*)
        echo "No bootstrap token and the bootstrap role does not exist yet; nothing to configure"
        exit 0
        ;;
    esac
    echo "Bootstrap login failed: $reason" >&2
    exit 1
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
