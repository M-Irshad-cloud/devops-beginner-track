# Usage:  . .\tools\ci.ps1 ; Get-CiStatus     (reports the workflow run for your current HEAD commit)
function Get-CiStatus([int]$MaxMinutes = 12) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $sha = (git rev-parse HEAD).Trim()
  $run = $null
  $end = (Get-Date).AddMinutes($MaxMinutes)
  while ((Get-Date) -lt $end) {
    $runs = (Invoke-RestMethod "https://api.github.com/repos/M-Irshad-cloud/devops-beginner-track/actions/runs?per_page=10").workflow_runs
    $run = $runs | Where-Object { $_.head_sha -eq $sha } | Select-Object -First 1
    if ($run -and $run.status -eq "completed") { break }
    Start-Sleep 20
  }
  if (-not $run) { "No workflow run found for $($sha.Substring(0,7)) (the path filter may have skipped it)"; return }
  "$($sha.Substring(0,7))  $($run.status)  $($run.conclusion)"
  (Invoke-RestMethod $run.jobs_url).jobs | ForEach-Object {
    "{0,-10} {1}  {2}" -f $_.name, $_.status, $_.conclusion
    $_.steps | Where-Object { $_.conclusion -eq "failure" } | ForEach-Object { "    FAILED STEP: " + $_.name }
  }
}
