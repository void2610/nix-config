# 管理者権限が要る Windows 側の設定を host.psd1 に収束させる。何度流しても同じ状態になるよう冪等に書く。
# UAC の確認は 1 回で済むよう、管理者が要るものはすべてここに集める。管理者が要らないものは apply-user.ps1 に置く
#Requires -Version 7
param()

. (Join-Path $PSScriptRoot 'lib.ps1')

# 非昇格で起動されたら自分を昇格して起動し直す。昇格側の終了を待ち、結果のログを読めるようにする
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  $p = Start-Process pwsh -Verb RunAs -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  $p.WaitForExit()
  exit $p.ExitCode
}

$cfg = Get-HostConfig
$log = 'apply-admin'
$rebootReasons = @()
Write-WinhostLog $log '=== apply-admin start ==='

# 1. 電源: 常駐機が寝ると Worker も CI も止まるため、AC 電源時のスリープと休止を切る
& powercfg /change standby-timeout-ac 0
& powercfg /change hibernate-timeout-ac 0
# 休止状態を無効にすると高速スタートアップも止まり、再起動のたびに確実にまっさらな状態で立ち上がる
& powercfg /hibernate off
# 画面が消えた後の復帰でサインインを求めない。ロック画面に入るとダイアログ番人の UI 操作が届かなくなる
& powercfg /setacvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 0
& powercfg /setactive SCHEME_CURRENT
Write-WinhostLog $log 'power: sleep/hibernate disabled, console lock off'

# 2. Windows Update のアクティブ時間: 作業時間中の自動再起動を避ける。自動調整されると守りたい時間帯がずれるので切る
$wu = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
New-Item -Path $wu -Force | Out-Null
Set-ItemProperty -Path $wu -Name ActiveHoursStart -Value $cfg.ActiveHours.Start -Type DWord
Set-ItemProperty -Path $wu -Name ActiveHoursEnd -Value $cfg.ActiveHours.End -Type DWord
Set-ItemProperty -Path $wu -Name SmartActiveHoursState -Value 0 -Type DWord
Write-WinhostLog $log "windows update: active hours $($cfg.ActiveHours.Start)-$($cfg.ActiveHours.End)"

# 3. パッケージ: winget で宣言の一覧どおりに揃える。入っているものは飛ばす
# winget はパイプ先へ UTF-8 で出すが、日本語環境の既定 (CP932) で読むとログが文字化けするので、この間だけ UTF-8 で受ける
$prevEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = [Text.Encoding]::UTF8
foreach ($id in $cfg.Packages) {
  $null = & winget list --id $id --exact --accept-source-agreements --disable-interactivity 2>&1
  if ($LASTEXITCODE -eq 0) { Write-WinhostLog $log "winget: $id already installed"; continue }
  Write-WinhostLog $log "winget: installing $id"
  & winget install --id $id --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 |
    ForEach-Object { Write-WinhostLog $log "  $_" }
  Write-WinhostLog $log "winget: $id exit=$LASTEXITCODE"
}
[Console]::OutputEncoding = $prevEncoding

# Tailscale: ログイン前 (自動ログインの前や再起動直後) から tailnet につながるよう unattended にする。
# ログイン自体はブラウザでの認証が要るので人の作業で、未ログインのうちは飛ばす
$ts = 'C:\Program Files\Tailscale\tailscale.exe'
if (Test-Path $ts) {
  $null = & $ts status 2>&1
  if ($LASTEXITCODE -eq 0) {
    & $ts set --unattended=true
    Write-WinhostLog $log 'tailscale: unattended'
  } else {
    Write-WinhostLog $log 'tailscale: not logged in yet (login is manual)'
  }
}

# 4. コンピューター名: Tailscale 名と WSL のホスト名を揃えるため固定する。反映には再起動が要る
if ($env:COMPUTERNAME -ne $cfg.ComputerName) {
  Rename-Computer -NewName $cfg.ComputerName -Force -WarningAction SilentlyContinue
  $rebootReasons += "コンピューター名を $($cfg.ComputerName) に変更"
  Write-WinhostLog $log "computer name: $env:COMPUTERNAME -> $($cfg.ComputerName) (reboot required)"
}

# 5. WSL: 未導入なら機能を有効にして本体を入れる (ディストリビューションは apply-user.ps1 が NixOS-WSL を入れる)
if (-not (Test-WslReady)) {
  Write-WinhostLog $log 'wsl: installing (no distribution)'
  & wsl.exe --install --no-distribution 2>&1 | ForEach-Object { Write-WinhostLog $log ("  " + "$_".Replace("`0", '')) }
  # 機能は有効と記録されたのに本体が無い (同時に入った累積更新に処理を潰された) 場合、wsl --install は何もしないので、
  # 状態を記録したうえで DISM で入れ直す (3010 = 再起動で反映、が期待する結果)
  if (-not (Test-VmPlatformPayload)) {
    & dism.exe /online /get-featureinfo /featurename:VirtualMachinePlatform /English 2>&1 |
      Where-Object { "$_" -match 'State|Restart' } | ForEach-Object { Write-WinhostLog $log "  dism: $_" }
    & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart /English 2>&1 |
      Where-Object { "$_" -match '\S' -and "$_" -notmatch '%' } | ForEach-Object { Write-WinhostLog $log "  dism enable: $_" }
    Write-WinhostLog $log "wsl: dism enable-feature exit=$LASTEXITCODE"
  }
  $rebootReasons += 'WSL の有効化'
} else {
  & wsl.exe --update 2>&1 | Out-Null
  Write-WinhostLog $log 'wsl: ready (updated)'
}

# 6. Hyper-V ファイアウォール: mirrored networking では WSL への外からの接続が既定で遮断されるため、sshd の番号だけ開ける。
# WSL の VM 作成者 ID は Microsoft の文書に載っている固定値。WSL の導入直後 (再起動前) はまだ登録されていないので、その場合は次回に回す
$wslCreator = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
if (Get-Command New-NetFirewallHyperVRule -ErrorAction SilentlyContinue) {
  $ruleName = "winhost-wsl-ssh-$($cfg.Wsl.SshPort)"
  try {
    if (-not (Get-NetFirewallHyperVRule -Name $ruleName -ErrorAction SilentlyContinue)) {
      New-NetFirewallHyperVRule -Name $ruleName -DisplayName "WSL sshd ($($cfg.Wsl.SshPort))" -Direction Inbound `
        -VMCreatorId $wslCreator -Protocol TCP -LocalPorts $cfg.Wsl.SshPort -Action Allow -ErrorAction Stop | Out-Null
    }
    Write-WinhostLog $log "hyper-v firewall: $ruleName ok"
  } catch {
    Write-WinhostLog $log "hyper-v firewall: skipped ($($_.Exception.Message)); rerun after reboot"
  }
}

# 7. Windows 本体の OpenSSH Server: m1 から管理者の作業を UAC 無しで流す口。単独でも流せるよう別のスクリプトに分けてある
& (Join-Path $PSScriptRoot 'apply-openssh.ps1')
# 機能が Staged で止まり再起動待ちのとき、apply-openssh.ps1 は 3010 で終わる。下で再起動待ちの印を消さないよう理由に足す
if ($LASTEXITCODE -eq 3010) { $rebootReasons += 'OpenSSH Server の導入' }

if ($rebootReasons.Count -gt 0) {
  # 再起動待ちの理由を残し、apply-user.ps1 と人間の両方が分かるようにする
  Set-Content -Path (Join-Path (Get-WinhostLogDir) 'reboot-required.txt') -Value ($rebootReasons -join "`n") -Encoding utf8
  Write-WinhostLog $log "REBOOT REQUIRED: $($rebootReasons -join ', ')"
} else {
  Remove-Item (Join-Path (Get-WinhostLogDir) 'reboot-required.txt') -ErrorAction SilentlyContinue
}
Write-WinhostLog $log '=== apply-admin done ==='
