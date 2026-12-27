path "kv/metadata/shared" {
  capabilities = ["list"]
}
path "kv/metadata/shared/*" {
  capabilities = ["list"]
}
path "kv/data/catalog" {
  capabilities = ["read"]
}
