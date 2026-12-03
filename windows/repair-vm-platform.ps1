# 仮想マシン プラットフォーム (WSL2 の VM 基盤) の入れ直し。
# 機能の有効化と同時に Windows Update の累積更新が入ると、記録上は「有効」なのに本体 (vmcompute など) が入らないことがある。
# その状態では DISM の enable-feature も wsl --install も「有効済み」として何もしないため、一度無効にしてから有効にし直す。
# 無効 → 再起動 → 有効 → 再起動 の 2 回の再起動が要る。2 段目は SYSTEM のスタートアップタスクに任せ、UAC は最初の 1 回で済ませる
#Requires -Version 7
param(
  # 2 段目 (スタートアップタスクから SYSTEM で起動される) のときに付く
  [switch]$Stage2,
  # SYSTEM ではホームが別になるので、ログの置き場は 1 段目が渡す
  [string]$LogDir
)

. (Join-Path $PSScriptRoot 'lib.ps1')

$taskName = 'winhost-repair-vm-platform'

function Write-RepairLog([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  Add-Content -Path (Join-Path $LogDir 'repair-vm-platform.log') -Value $line -Encoding utf8
  Write-Host $line
}

if ($Stage2) {
  # 2 段目: 機能を有効にし直し、タスクを消して再起動する。再起動で本体が展開される
  Write-RepairLog 'stage2: enabling VirtualMachinePlatform'
  & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart /English 2>&1 |
    Where-Object { "$_" -match '\S' -and "$_" -notmatch '%' } | ForEach-Object { Write-RepairLog "  $_" }
  Write-RepairLog "stage2: dism exit=$LASTEXITCODE"
  & schtasks.exe /Delete /TN $taskName /F | Out-Null
  Write-RepairLog 'stage2: rebooting in 60s'
  & shutdown.exe /r /t 60 /c 'winhost: 仮想マシン プラットフォームの入れ直し (2/2)'
  exit 0
}

# 1 段目は管理者が要る。非昇格なら自分を昇格して起動し直す
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  $p = Start-Process pwsh -Verb RunAs -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  $p.WaitForExit()
  exit $p.ExitCode
}

$LogDir = Get-WinhostLogDir
if (Test-VmPlatformPayload) {
  Write-RepairLog 'vmcompute is present; nothing to repair'
  exit 0
}

# 1 段目: 無効にし、次の起動で 2 段目を SYSTEM で走らせるタスクを置いて再起動する
Write-RepairLog 'stage1: disabling VirtualMachinePlatform'
& dism.exe /online /disable-feature /featurename:VirtualMachinePlatform /norestart /English 2>&1 |
  Where-Object { "$_" -match '\S' -and "$_" -notmatch '%' } | ForEach-Object { Write-RepairLog "  $_" }
Write-RepairLog "stage1: dism exit=$LASTEXITCODE"

$pwsh = (Get-Command pwsh).Source
$action = New-ScheduledTaskAction -Execute $pwsh -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Stage2 -LogDir `"$LogDir`""
$trigger = New-ScheduledTaskTrigger -AtStartup
# 起動直後はサービスが揃っていないことがあるので少し待つ
$trigger.Delay = 'PT1M'
$principalSys = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principalSys -Force | Out-Null
Write-RepairLog 'stage1: stage2 task registered; rebooting in 30s'
& shutdown.exe /r /t 30 /c 'winhost: 仮想マシン プラットフォームの入れ直し (1/2)'
