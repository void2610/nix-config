# WSL (NixOS) を起こし続けるための常駐スクリプト。タスクスケジューラがログオン時に起動する。
# WSL は使われていないと止まり、Windows の起動直後も自動では立ち上がらない。止まっていると Quartetto の SSH 中継 が WSL の sshd に届かない
. (Join-Path $PSScriptRoot '..\lib.ps1')
$cfg = Get-HostConfig
$log = 'wsl-keepalive'

while ($true) {
  if (Test-WslDistro $cfg.Wsl.Distro) {
    Write-WinhostLog $log "starting keepalive for $($cfg.Wsl.Distro)"
    # sleep を握り続けるプロセスがある間は WSL がディストリビューションを止めない。終わったら起こし直す
    & wsl.exe -d $cfg.Wsl.Distro --exec /run/current-system/sw/bin/sleep infinity
    Write-WinhostLog $log "keepalive exited ($LASTEXITCODE); restarting in 30s"
  }
  Start-Sleep -Seconds 30
}
