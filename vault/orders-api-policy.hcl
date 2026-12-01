# The orders-api may read its own secrets, and nothing else
path "secret/data/orders-api/*" {
  capabilities = ["read"]
}
