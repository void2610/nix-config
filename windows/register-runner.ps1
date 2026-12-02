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
$dir = $cfg.Runner.Dir

if (-not (Test-Path (Join-Path $dir 'config.cmd'))) { throw "ランナー本体がありません。先に apply-user.ps1 を流してください ($dir)" }
if ((Test-Path (Join-Path $dir '.runner')) -and -not $Force) {
  Write-WinhostLog $log 'already registered; use -Force to re-register'
  return
}

$token = (& gh api -X POST "orgs/$($cfg.Runner.Org)/actions/runners/registration-token" --jq .token)
if ($LASTEXITCODE -ne 0 -or -not $token) { throw 'gh で登録トークンを発行できませんでした (gh auth login と admin:org 権限を確認)' }

Push-Location $dir
try {
  # --work は既定の _work のまま (ランナー直下) にし、Unity の Library を SSD 上で残し続ける
  & .\config.cmd --unattended --url $cfg.Runner.Url --token $token --name $cfg.Runner.Name --labels $cfg.Runner.Labels --work _work --replace
  if ($LASTEXITCODE -ne 0) { throw "config.cmd failed ($LASTEXITCODE)" }
} finally {
  Pop-Location
  $token = $null
}
Write-WinhostLog $log "registered $($cfg.Runner.Name) to $($cfg.Runner.Url) with labels $($cfg.Runner.Labels)"

# 登録直後から待ち受けるよう、ログオン時タスクをその場で起こす
Start-ScheduledTask -TaskName 'winhost-actions-runner' -ErrorAction SilentlyContinue
