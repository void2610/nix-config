# GitHub Actions の self-hosted ランナーを組織に登録する。登録は一度きりなので apply-user.ps1 とは分ける。
# 登録トークンは gh で発行してそのまま config.cmd へ渡し、画面にもファイルにも残さない。
# 前提: Windows 側の gh に、組織のランナーを管理できる権限 (admin:org) でログイン済みであること
#Requires -Version 7
param(
  # 既に登録済みでも登録し直す (ランナー名やラベルを変えたとき)
  [switch]$Force
)

. (Join-Path $PSScriptRoot 'lib.ps1')
$ErrorActionPreference = 'Stop'
$cfg = Get-HostConfig
$log = 'register-runner'
$todo = @(Get-RunnerSlots $cfg | Where-Object { $Force -or -not (Test-Path (Join-Path $_.Dir '.runner')) })
if ($todo.Count -eq 0) {
  Write-WinhostLog $log 'already registered; use -Force to re-register'
  return
}
foreach ($r in $todo) {
  if (-not (Test-Path (Join-Path $r.Dir 'config.cmd'))) { throw "ランナー本体がありません。先に apply-user.ps1 を流してください ($($r.Dir))" }
}

# 登録トークンは 1 時間有効で、同じトークンで複数のランナーを登録できる
$token = (& gh api -X POST "orgs/$($cfg.Runner.Org)/actions/runners/registration-token" --jq .token)
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'gh で登録トークンを発行できませんでした (gh auth login と admin:org 権限を確認)' }

try {
  foreach ($r in $todo) {
    Push-Location $r.Dir
    try {
      # --work は既定の _work のまま (ランナー直下) にし、Unity の Library を SSD 上で残し続ける
      & .\config.cmd --unattended --url $cfg.Runner.Url --token $token --name $r.Name --labels $cfg.Runner.Labels --work _work --replace
      if ($LASTEXITCODE -ne 0) { throw "config.cmd failed for $($r.Name) ($LASTEXITCODE)" }
    } finally {
      Pop-Location
    }
    Write-WinhostLog $log "registered $($r.Name) to $($cfg.Runner.Url) with labels $($cfg.Runner.Labels)"
  }
} finally {
  $token = $null
}

# 登録直後から待ち受けるよう、ログオン時タスクをその場で起こす
Start-ScheduledTask -TaskName 'winhost-actions-runner' -ErrorAction SilentlyContinue
