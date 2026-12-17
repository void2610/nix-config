# Unity Editor をプロジェクトを開いた状態で常駐させるスクリプト。タスクスケジューラがログオン時に起動する。
# Worker は WSL から uloop でこの Editor を操作するため、落ちていたら開き直す。
# 手で止めたいときは %USERPROFILE%\.local\state\winhost\unity-editor.disabled を置くと開き直さなくなる
. (Join-Path $PSScriptRoot '..\lib.ps1')
$cfg = Get-HostConfig
$log = 'unity-editor'
$unityExe = Get-UnityExe $cfg
$project = $cfg.Unity.ProjectPath
$disabled = Join-Path (Get-WinhostStateDir) 'unity-editor.disabled'

while ($true) {
  # CI のバッチ実行 (別の projectPath) と区別するため、対話で開いていてコマンドラインにこのプロジェクトのパスを含む Unity だけを数える
  if (-not (Test-Path $disabled) -and (Test-Path $unityExe) -and (Test-Path (Join-Path $project 'ProjectSettings')) -and -not (Get-UnityEditorProcess $project)) {
    Write-WinhostLog $log "launching $unityExe -projectPath $project"
    # Start-Process (ShellExecute) で起こすと App Paths のせいで Editor の環境に PATH が二重にでき、UPM が git を見つけられない (lib.ps1 を参照)。
    # uloop V2 のプロジェクトのために Windows 版の Node も Path に足す。GUI アプリなので終了は待たず、次の周回で生死を見る
    $editorPid = Start-UnityEditor -UnityExe $unityExe -ProjectPath $project -PrependPath @($cfg.Node.Dir)
    Write-WinhostLog $log "launched pid $editorPid"
    # 起動直後はまだプロセスのコマンドラインが取れないことがあるので、二重起動しないよう長めに待つ
    Start-Sleep -Seconds 180
  }
  Start-Sleep -Seconds 60
}
