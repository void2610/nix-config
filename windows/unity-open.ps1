# 指定の Unity プロジェクトを、利用ユーザーの対話セッションの Unity Editor で開く。WSL の unity-open (home-linux/profiles/wsl.nix) が呼ぶ。
# apply-user.ps1 が lib.ps1・host.psd1 と一緒に Get-WinhostDeployDir へ写し、WSL からはその写しを起こす (clone の枝が切り替わっても消えないように)。
# 起こし方は常駐タスク (tasks/unity-editor.ps1) と同じ Start-UnityEditor にそろえる。Start-Process で起こすと UPM が git を見つけられないため (lib.ps1 を参照)
param(
  # 開くプロジェクトの Windows のパス (例: C:\Users\izumi\Documents\GitHub\color-recollection)
  [Parameter(Mandatory)][string]$ProjectPath
)

. (Join-Path $PSScriptRoot 'lib.ps1')
$ErrorActionPreference = 'Stop'
# WSL 側で読むので、日本語のメッセージが化けないよう UTF-8 で出す
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$cfg = Get-HostConfig
$log = 'unity-open'
$unityExe = Get-UnityExe $cfg
$project = $ProjectPath.TrimEnd('\')

if (-not (Test-Path (Join-Path $project 'ProjectSettings\ProjectVersion.txt'))) {
  throw "Unity プロジェクトではありません: $project"
}
if (-not (Test-Path $unityExe)) { throw "Unity Editor がありません: $unityExe (apply-user.ps1)" }

# 同じプロジェクトをすでに開いているなら、二重に開かず (Unity はロックで拒む) そのまま終える。Worker が何度呼んでもよいようにする
$running = @(Get-UnityEditorProcess $project)
if ($running.Count -gt 0) {
  Write-Output "already open: $project (pid $($running.ProcessId -join ', '))"
  return
}
# 別のプロジェクトの Editor が開いていても開ける (RAM の配分は README を参照)。何が並んでいるかだけ見せる
foreach ($p in @(Get-UnityEditorProcess)) { Write-Output "note: another Editor is open (pid $($p.ProcessId))" }

$editorPid = Start-UnityEditor -UnityExe $unityExe -ProjectPath $project -PrependPath @($cfg.Node.Dir)
Write-WinhostLog $log "launched pid $editorPid for $project"
Write-Output "launched: $project (pid $editorPid). log: $(Join-Path $env:LOCALAPPDATA 'Unity\Editor\Editor.log')"
