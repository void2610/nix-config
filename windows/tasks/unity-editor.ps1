# Unity Editor をプロジェクトを開いた状態で常駐させるスクリプト。タスクスケジューラがログオン時に起動する。
# Worker は WSL から uloop でこの Editor を操作するため、落ちていたら開き直す。
# 手で止めたいときは %USERPROFILE%\.local\state\winhost\unity-editor.disabled を置くと開き直さなくなる
. (Join-Path $PSScriptRoot '..\lib.ps1')
$cfg = Get-HostConfig
$log = 'unity-editor'
$unityExe = Get-UnityExe $cfg
$project = $cfg.Unity.ProjectPath
$disabled = Join-Path (Get-WinhostStateDir) 'unity-editor.disabled'

function Test-EditorRunning {
  # CI のバッチ実行 (別の projectPath) と区別するため、コマンドラインにこのプロジェクトのパスを含む Unity だけを数える
  $procs = Get-CimInstance Win32_Process -Filter "Name = 'Unity.exe'" -ErrorAction SilentlyContinue
  foreach ($p in $procs) {
    if ($p.CommandLine -and $p.CommandLine.ToLower().Contains($project.ToLower()) -and $p.CommandLine -notmatch '-batchmode') { return $true }
  }
  return $false
}

while ($true) {
  if (-not (Test-Path $disabled) -and (Test-Path $unityExe) -and (Test-Path (Join-Path $project 'ProjectSettings')) -and -not (Test-EditorRunning)) {
    Write-WinhostLog $log "launching $unityExe -projectPath $project"
    # GUI アプリなので終了は待たず、次の周回で生死を見る
    Start-Process -FilePath $unityExe -ArgumentList @('-projectPath', "`"$project`"")
    # 起動直後はまだプロセスのコマンドラインが取れないことがあるので、二重起動しないよう長めに待つ
    Start-Sleep -Seconds 180
  }
  Start-Sleep -Seconds 60
}
