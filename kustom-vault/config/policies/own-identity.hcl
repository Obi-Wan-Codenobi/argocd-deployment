path "kv/data/sa/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_namespace}}/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_name}}/*" {
  capabilities = ["read"]
}
path "kv/metadata/sa/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_namespace}}/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_name}}" {
  capabilities = ["list"]
}
path "kv/metadata/sa/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_namespace}}/{{identity.entity.aliases.__K8S_ACCESSOR__.metadata.service_account_name}}/*" {
  capabilities = ["read", "list"]
}
