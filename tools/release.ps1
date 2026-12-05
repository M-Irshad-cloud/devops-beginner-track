# Helpers for the blue-green / canary exercise. Load with:  . .\tools\release.ps1
function Set-Release {
  param(
    [string]$Blue = "sha-0004ea0", [int]$BlueN = 2,
    [string]$Green = "sha-f1366e3", [int]$GreenN = 0,
    [string]$Mode = "active", [string]$Active = "blue",
    [Parameter(Mandatory = $true)][string]$Msg
  )
  $y = @"
image:
  repository: ghcr.io/m-irshad-cloud/devops-beginner-track
  pullPolicy: IfNotPresent

containerPort: 5000

blue:
  tag: $Blue
  replicas: $BlueN
green:
  tag: $Green
  replicas: $GreenN

service:
  mode: $Mode
  activeTrack: $Active
  port: 80

resources:
  requests:
    cpu: 50m
    memory: 64Mi
  limits:
    cpu: 200m
    memory: 128Mi
"@
  Set-Content -Path charts\hello-release\values.yaml -Value $y -Encoding ascii
  helm lint --strict charts\hello-release | Out-Null
  if ($LASTEXITCODE -ne 0) {
    git checkout -- charts\hello-release\values.yaml
    throw "The chart rejected these values (see: helm lint --strict charts\hello-release). Change reverted, nothing committed."
  }
  git add charts\hello-release\values.yaml
  git commit -q -m $Msg
  git push -q
  $global:LastCommit = (git rev-parse HEAD).Trim()
  kubectl annotate application hello-bg -n argocd argocd.argoproj.io/refresh=hard --overwrite | Out-Null
  "committed $($global:LastCommit.Substring(0,7)): $Msg"
}

# Wait until ArgoCD has synced THIS commit and everything is healthy
function Wait-Release([int]$Seconds = 120) {
  $end = (Get-Date).AddSeconds($Seconds)
  $rev = ""; $st = ""
  while ((Get-Date) -lt $end) {
    $rev = kubectl get application hello-bg -n argocd -o jsonpath='{.status.sync.revision}' 2>$null
    $st  = kubectl get application hello-bg -n argocd -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>$null
    if ($rev -eq $global:LastCommit -and $st -eq "Synced/Healthy") { return "ready at $($rev.Substring(0,7)) ($st)" }
    Start-Sleep 4
  }
  "timed out: revision=$rev state=$st (expected $($global:LastCommit))"
}

function Show-Release {
  kubectl get deploy -l app.kubernetes.io/instance=hello-bg -L version
  kubectl get svc -l app.kubernetes.io/instance=hello-bg -o custom-columns="NAME:.metadata.name,SELECTOR:.spec.selector"
}

# Send N requests from INSIDE the cluster (a port-forward would stick to one pod) and count the answers
function Test-Traffic([string]$Svc = "hello-bg", [int]$N = 100) {
  $name = "probe-" + (Get-Random -Maximum 99999)
  $cmd = "sleep 3; for i in `$(seq 1 $N); do wget -q -O- http://$Svc/; echo; done"
  kubectl run $name --rm -i --restart=Never --image=busybox:1.36 -- sh -c $cmd 2>$null |
    Where-Object { $_ -match "message" } |
    Group-Object | Sort-Object Count -Descending |
    Select-Object Count, Name | Format-Table -AutoSize
}
