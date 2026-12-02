# Helpers for the Vault dev server. Load with:  . .\tools\vault.ps1
$global:VaultAddr = "http://localhost:8200"

# Run the vault CLI inside the container as the dev root token
function v { docker-compose exec -T -e VAULT_TOKEN=dev-root-token vault vault @args }

function Wait-Vault {
  $ok = $false
  1..30 | ForEach-Object {
    if (-not $ok) {
      if ((curl.exe -s -o NUL -w "%{http_code}" "$global:VaultAddr/v1/sys/health") -eq "200") { $ok = $true; "Vault ready" } else { Start-Sleep 2 }
    }
  }
  if (-not $ok) { throw "Vault did not become ready" }
}

# Dev-mode Vault forgets everything on restart, so setup lives in code
function Initialize-Vault {
  Wait-Vault
  v audit enable file file_path=stdout 2>&1 | Out-Null
  v policy write orders-api /vault-config/orders-api-policy.hcl | Out-Null
  if (-not ((v auth list | Out-String) -match "approle/")) { v auth enable approle | Out-Null }
  v write auth/approle/role/orders-api token_policies=orders-api token_ttl=1m token_max_ttl=5m | Out-Null
  v kv put secret/orders-api/db username=orders_app password=pw-v1 | Out-Null
  v kv put secret/other/thing key=not-for-the-orders-api | Out-Null
  $global:RoleId   = ((v read -field=role_id auth/approle/role/orders-api/role-id) | Out-String).Trim()
  $global:SecretId = ((v write -f -field=secret_id auth/approle/role/orders-api/secret-id) | Out-String).Trim()
  "Vault bootstrapped. role_id and secret_id issued (lengths $($global:RoleId.Length) and $($global:SecretId.Length))."
}

# What an application does: log in with AppRole, get a short-lived token
function Get-AppToken {
  $body = @{ role_id = $global:RoleId; secret_id = $global:SecretId } | ConvertTo-Json
  (Invoke-RestMethod -Method Post -Uri "$global:VaultAddr/v1/auth/approle/login" -ContentType "application/json" -Body $body).auth
}

# Call the Vault HTTP API with a token; a denial comes back as text instead of an exception
function Invoke-Vault([string]$Method, [string]$Path, [string]$Token, $Body = $null) {
  $p = @{ Method = $Method; Uri = "$global:VaultAddr/v1/$Path"; Headers = @{ "X-Vault-Token" = $Token }; ContentType = "application/json"; ErrorAction = "Stop" }
  if ($Body) { $p.Body = ($Body | ConvertTo-Json -Depth 5) }
  try { Invoke-RestMethod @p } catch { "HTTP $([int]$_.Exception.Response.StatusCode) (denied)" }
}

# The "secret zero" problem: the app needs these two values just to log in.
# They go in a git-ignored .env that Compose reads, never into the repo.
function Write-VaultEnv {
  $path = Join-Path (Get-Location).Path ".env"
  [System.IO.File]::WriteAllText($path, "VAULT_ROLE_ID=$($global:RoleId)`nVAULT_SECRET_ID=$($global:SecretId)`n")
  ".env written (git-ignored, LF line endings). Recreate the app to pick it up:  docker-compose up -d app"
}
