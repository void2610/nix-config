# GitHub Actions の self-hosted ランナーを対話セッションで常駐させるスクリプト。タスクスケジューラがログオン時に起動する。
# サービス (Session 0) で動かすと Unity のライセンスと GUI 前提が崩れて詰まるため、run.cmd を利用ユーザーのセッションで回す
. (Join-Path $PSScriptRoot '..\lib.ps1')
$cfg = Get-HostConfig
$log = 'actions-runner'
$runnerLog = Join-Path (Get-WinhostLogDir) 'actions-runner-output.log'

while ($true) {
  if (Test-Path (Join-Path $cfg.Runner.Dir '.runner')) {
    Write-WinhostLog $log 'starting run.cmd'
    Push-Location $cfg.Runner.Dir
    # run.cmd は自己更新のときに自分で再起動するので、終わったら少し待ってから起こし直すだけでよい
    & cmd.exe /c "run.cmd >> `"$runnerLog`" 2>&1"
    Pop-Location
    Write-WinhostLog $log "run.cmd exited ($LASTEXITCODE); restarting in 30s"
  }
  Start-Sleep -Seconds 30
}
