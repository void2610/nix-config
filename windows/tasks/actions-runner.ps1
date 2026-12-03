# GitHub Actions の self-hosted ランナーを対話セッションで常駐させるスクリプト。タスクスケジューラがログオン時に起動する。
# サービス (Session 0) で動かすと Unity のライセンスと GUI 前提が崩れて詰まるため、run.cmd を利用ユーザーのセッションで回す
param(
  # 1 つのランナーだけを回す。省略するとランナーごとに自分を子として起こし、全部を同時に回す
  [string]$Runner
)
. (Join-Path $PSScriptRoot '..\lib.ps1')
$cfg = Get-HostConfig
$slots = @(Get-RunnerSlots $cfg)

if (-not $Runner) {
  # タスクが起こし直されたとき、前の回の子とランナーが残っていると同じランナーが二重に動くので先に止める
  $runnerBins = @($slots | ForEach-Object { Join-Path $_.Dir 'bin\' })
  Get-CimInstance Win32_Process | Where-Object {
    $p = $_
    ($p.ProcessId -ne $PID -and $p.CommandLine -like "*$PSCommandPath*-Runner*") -or
    ($p.ExecutablePath -and @($runnerBins | Where-Object { $p.ExecutablePath -like "$_*" }).Count -gt 0)
  } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  $children = foreach ($s in $slots) {
    Start-Process -FilePath (Get-Process -Id $PID).Path -WindowStyle Hidden -PassThru -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Runner', $s.Name
    )
  }
  # タスクスケジューラから見て 1 つのタスクのまま動き続けるよう、子が全部終わるまで待つ
  $children | Wait-Process
  return
}

$slot = $slots | Where-Object Name -eq $Runner
if (-not $slot) { throw "host.psd1 に無いランナーです: $Runner" }
$log = "actions-runner-$Runner"
$runnerLog = Join-Path (Get-WinhostLogDir) "actions-runner-output-$Runner.log"

while ($true) {
  if (Test-Path (Join-Path $slot.Dir '.runner')) {
    Write-WinhostLog $log 'starting run.cmd'
    Push-Location $slot.Dir
    # run.cmd は自己更新のときに自分で再起動するので、終わったら少し待ってから起こし直すだけでよい
    & cmd.exe /c "run.cmd >> `"$runnerLog`" 2>&1"
    Pop-Location
    Write-WinhostLog $log "run.cmd exited ($LASTEXITCODE); restarting in 30s"
  }
  Start-Sleep -Seconds 30
}
