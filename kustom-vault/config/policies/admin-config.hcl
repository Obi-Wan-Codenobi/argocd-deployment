path "sys/mounts" {
  capabilities = ["read", "list"]
}
path "sys/mounts/kv" {
  capabilities = ["create", "read", "update", "sudo"]
}
path "sys/auth" {
  capabilities = ["read", "list"]
}
path "sys/auth/kubernetes" {
  capabilities = ["create", "read", "update", "sudo"]
}
path "auth/kubernetes/config" {
  capabilities = ["create", "read", "update"]
}
path "auth/kubernetes/role/*" {
  capabilities = ["create", "read", "update", "list"]
}
path "sys/policies/acl/*" {
  capabilities = ["create", "read", "update", "list"]
}
