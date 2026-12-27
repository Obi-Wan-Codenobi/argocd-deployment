path "kv/data/ns/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_namespace}}/*" {
  capabilities = ["read"]
}
path "kv/metadata/ns/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_namespace}}/*" {
  capabilities = ["read", "list"]
}
