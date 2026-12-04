# 管理者権限の要らない Windows 側の設定を host.psd1 に収束させる。何度流しても同じ状態になるよう冪等に書く。
# 利用ユーザーのまま流す。WSL のディストリビューションはユーザー単位で登録されるため、昇格して入れると扱いがずれる
#Requires -Version 7
param(
  # NixOS の再構築 (nixos-rebuild switch) を飛ばす。Windows 側だけ直したいときに使う
  [switch]$SkipNixosRebuild
)

. (Join-Path $PSScriptRoot 'lib.ps1')
$ErrorActionPreference = 'Stop'
# wsl.exe は既定で UTF-16 を出してログが崩れるので UTF-8 で出させ、Unity CLI の出力と合わせて UTF-8 で読む
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$cfg = Get-HostConfig
$log = 'apply-user'
$pending = @()
Write-WinhostLog $log '=== apply-user start ==='

# 1. 置き場: 管理者で作ると所有者が Administrators になり利用ユーザーが書けなくなるため、ここで利用ユーザーとして作る
$runners = @(Get-RunnerSlots $cfg)
foreach ($d in @($cfg.Unity.EditorRoot) + @($runners.Dir) + @(Split-Path $cfg.Wsl.Location -Parent)) {
  New-Item -ItemType Directory -Force -Path $d | Out-Null
}

# 2. .wslconfig: mirrored networking で WSL から Windows 側の localhost (Unity の uloop / MCP) に届くようにし、
# 放置で VM が止まって Conductor の SSH が通らなくなるのを防ぎ、Unity と RAM を分け合うよう上限を付ける
$wslconfig = @"
# windows/apply-user.ps1 が host.psd1 から生成する。手で直さず host.psd1 を直して流し直す
[wsl2]
networkingMode=mirrored
memory=$($cfg.Wsl.MemoryGB)GB
vmIdleTimeout=-1

[experimental]
# mirrored では既定で Windows 自身から自分の LAN / Tailscale アドレス宛ての通信が WSL に折り返されない。
# 外から入れるかを w1 の上で確かめられるよう、また Windows 側の CI から WSL のサービスを同じアドレスで叩けるよう許す
hostAddressLoopback=true
"@
$wslconfigPath = Join-Path $env:USERPROFILE '.wslconfig'
if (-not (Test-Path $wslconfigPath) -or ((Get-Content $wslconfigPath -Raw) -ne $wslconfig)) {
  Set-Content -Path $wslconfigPath -Value $wslconfig -Encoding utf8 -NoNewline
  Write-WinhostLog $log '.wslconfig: written (takes effect after wsl --shutdown)'
}

# 3. GitHub Actions ランナー本体: 公式リリースを sha256 で検証して展開する。登録 (config.cmd) は register-runner.ps1 が行う
foreach ($r in $runners) {
if (-not (Test-Path (Join-Path $r.Dir 'run.cmd'))) {
  $zip = Join-Path $env:TEMP "actions-runner-win-x64-$($cfg.Runner.Version).zip"
  $url = "https://github.com/actions/runner/releases/download/v$($cfg.Runner.Version)/actions-runner-win-x64-$($cfg.Runner.Version).zip"
  Write-WinhostLog $log "runner: downloading $url"
  Invoke-WebRequest -Uri $url -OutFile $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $cfg.Runner.Sha256) { throw "runner: sha256 mismatch ($hash)" }
  Expand-Archive -Path $zip -DestinationPath $r.Dir -Force
  Remove-Item $zip
  Write-WinhostLog $log "runner: extracted to $($r.Dir)"
}
if (-not (Test-Path (Join-Path $r.Dir '.runner'))) { $pending += "ランナー登録 $($r.Name) (windows/register-runner.ps1)" }
}

# 4. Unity Editor: Unity CLI で、利用ユーザーが書ける場所へ入れる (Program Files だと版ごとに UAC が出る)。
# モジュールは入れない (EditMode テストと Worker の操作には Windows 用の本体だけで足りる)。規約への同意は人が Hub で行う
$unityCli = Get-UnityCli
$unityExe = Get-UnityExe $cfg
if (-not (Test-Path $unityExe)) {
  if (Test-Path $unityCli) {
    & $unityCli install-path --set $cfg.Unity.EditorRoot --no-banner 2>&1 | ForEach-Object { Write-WinhostLog $log "  $_" }
    Write-WinhostLog $log "unity: installing $($cfg.Unity.Version)"
    & $unityCli install $cfg.Unity.Version --changeset $cfg.Unity.Changeset --no-child-modules --non-interactive --no-banner --no-color 2>&1 |
      ForEach-Object { Write-WinhostLog $log "  $_" }
    if (Test-Path $unityExe) { Write-WinhostLog $log "unity: installed $unityExe" }
    else { $pending += "Unity $($cfg.Unity.Version) のインストール (apply-user.log を確認)" }
  } else {
    $pending += 'Unity CLI のインストール (apply-admin.ps1)'
  }
}
if (-not (Test-Path (Join-Path $cfg.Unity.ProjectPath 'ProjectSettings'))) { $pending += "Unity プロジェクトの clone ($($cfg.Unity.ProjectPath))" }

# 4b. uloop (Windows 版): Editor の uloop は本人だけが開ける Windows の名前付きパイプで待ち受けるため、WSL の Linux 版からは届かない。
# Windows 版の dispatcher を決まった場所に置き、WSL からは interop でこれを起動する (home-linux/profiles/wsl.nix の uloop)。
# 版の入れ替えを検出できるよう、置いた版を横のファイルに残す
$uloopExe = Join-Path $cfg.Uloop.Dir 'uloop.exe'
$uloopVer = Join-Path $cfg.Uloop.Dir 'version.txt'
if (-not (Test-Path $uloopExe) -or -not (Test-Path $uloopVer) -or ((Get-Content $uloopVer -Raw).Trim() -ne $cfg.Uloop.Version)) {
  $zip = Join-Path $env:TEMP "uloop-dispatcher-windows-amd64-$($cfg.Uloop.Version).zip"
  $url = "https://github.com/hatayama/unity-cli-loop/releases/download/dispatcher-v$($cfg.Uloop.Version)/uloop-dispatcher-windows-amd64.zip"
  Write-WinhostLog $log "uloop: downloading $url"
  Invoke-WebRequest -Uri $url -OutFile $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $cfg.Uloop.Sha256) { throw "uloop: sha256 mismatch ($hash)" }
  New-Item -ItemType Directory -Force -Path $cfg.Uloop.Dir | Out-Null
  Expand-Archive -Path $zip -DestinationPath $cfg.Uloop.Dir -Force
  Remove-Item $zip
  Set-Content -Path $uloopVer -Value $cfg.Uloop.Version -Encoding utf8
  Write-WinhostLog $log "uloop: installed $($cfg.Uloop.Version) to $uloopExe"
}

# 4b2. liminal (Windows 版): LiminalPalette の Editor を WSL から操作する CLI。uloop と同じく固定パスに置き、WSL からは interop で起こす。
# 単体の exe が公開されているので、sha256 で検証してそのまま置く。版の入れ替えを検出できるよう、置いた版を横のファイルに残す
$liminalExe = Join-Path $cfg.Liminal.Dir 'liminal.exe'
$liminalVer = Join-Path $cfg.Liminal.Dir 'version.txt'
if (-not (Test-Path $liminalExe) -or -not (Test-Path $liminalVer) -or ((Get-Content $liminalVer -Raw).Trim() -ne $cfg.Liminal.Version)) {
  $tmpExe = Join-Path $env:TEMP "liminal-$($cfg.Liminal.Version).exe"
  $url = "https://github.com/void2610/liminal-cli/releases/download/v$($cfg.Liminal.Version)/liminal-x86_64-pc-windows-msvc.exe"
  Write-WinhostLog $log "liminal: downloading $url"
  Invoke-WebRequest -Uri $url -OutFile $tmpExe
  $hash = (Get-FileHash $tmpExe -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $cfg.Liminal.Sha256) { throw "liminal: sha256 mismatch ($hash)" }
  New-Item -ItemType Directory -Force -Path $cfg.Liminal.Dir | Out-Null
  Move-Item $tmpExe $liminalExe -Force
  Set-Content -Path $liminalVer -Value $cfg.Liminal.Version -Encoding utf8
  Write-WinhostLog $log "liminal: installed $($cfg.Liminal.Version) to $liminalExe"
}

# 4c. Node (Windows 版): uloop V2 のプロジェクトは、Windows 版の dispatcher が Windows 側の npm.cmd で uloop-cli を起こすため Node 22 以上が要る。
# 管理者の要らない公式の zip を sha256 で検証して固定パスに展開する。版の入れ替えを検出できるよう、置いた版を横のファイルに残す
$nodeDir = $cfg.Node.Dir
$nodeVer = Join-Path $nodeDir 'version.txt'
if (-not (Test-Path (Join-Path $nodeDir 'npm.cmd')) -or -not (Test-Path $nodeVer) -or ((Get-Content $nodeVer -Raw).Trim() -ne $cfg.Node.Version)) {
  $name = "node-v$($cfg.Node.Version)-win-x64"
  $zip = Join-Path $env:TEMP "$name.zip"
  $url = "https://nodejs.org/dist/v$($cfg.Node.Version)/$name.zip"
  Write-WinhostLog $log "node: downloading $url"
  Invoke-WebRequest -Uri $url -OutFile $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $cfg.Node.Sha256) { throw "node: sha256 mismatch ($hash)" }
  # zip は node-v<版>-win-x64\ の下に入っているので、一時の場所に展開してから中身を固定パスへ入れ替える
  $tmp = Join-Path $env:TEMP "$name-extract"
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
  Expand-Archive -Path $zip -DestinationPath $tmp -Force
  Remove-Item $nodeDir -Recurse -Force -ErrorAction SilentlyContinue
  Move-Item (Join-Path $tmp $name) $nodeDir
  Remove-Item $tmp, $zip -Recurse -Force -ErrorAction SilentlyContinue
  Set-Content -Path $nodeVer -Value $cfg.Node.Version -Encoding utf8
  Write-WinhostLog $log "node: installed $($cfg.Node.Version) to $nodeDir"
}
# Windows 側で開くシェルや Editor からも node / npm が見えるよう、利用ユーザーの Path に足す (反映は次のログオンか新しく開いたシェルから)。
# WSL の interop は WSL の起動時の環境を引き継ぐため、WSL の uloop・unity-open はこれを待たず自分で Path に足す
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not (($userPath -split ';') -contains $nodeDir)) {
  [Environment]::SetEnvironmentVariable('Path', (@($nodeDir) + @($userPath -split ';' | Where-Object { $_ })) -join ';', 'User')
  Write-WinhostLog $log "node: added $nodeDir to user Path"
}

# 5. NixOS-WSL: WSL が使える状態なら公式リリースを sha256 で検証して登録する
$distro = $cfg.Wsl.Distro
if (-not (Test-WslReady)) {
  $pending += 'WSL の有効化と再起動 (apply-admin.ps1)'
} elseif (-not (Test-WslDistro $distro)) {
  $img = Join-Path $env:TEMP "nixos-$($cfg.Wsl.Release).wsl"
  if (-not (Test-Path $img) -or (Get-FileHash $img -Algorithm SHA256).Hash.ToLower() -ne $cfg.Wsl.Sha256) {
    Write-WinhostLog $log "wsl: downloading NixOS-WSL $($cfg.Wsl.Release)"
    Invoke-WebRequest -Uri "https://github.com/nix-community/NixOS-WSL/releases/download/$($cfg.Wsl.Release)/nixos.wsl" -OutFile $img
    $hash = (Get-FileHash $img -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $cfg.Wsl.Sha256) { throw "wsl: sha256 mismatch ($hash)" }
  }
  & wsl.exe --install --from-file $img --name $distro --location $cfg.Wsl.Location --no-launch 2>&1 |
    ForEach-Object { Write-WinhostLog $log ('  ' + "$_".Replace("`0", '')) }
  if (Test-WslDistro $distro) {
    Remove-Item $img -ErrorAction SilentlyContinue
    Write-WinhostLog $log "wsl: registered $distro at $($cfg.Wsl.Location)"
  } else {
    # 失敗しても Windows 側の残りの収束 (タスク登録など) は続ける。理由は上のログに残っている
    $pending += 'NixOS-WSL の登録 (apply-user.log を確認)'
  }
}

# 6. NixOS の構成を nix-config の flake に収束させる。初回は既定ユーザーの切り替えを伴う
if ((Test-WslDistro $distro) -and -not $SkipNixosRebuild) {
  $keyWin = Join-Path $env:USERPROFILE '.config\sops\age\keys.txt'
  if (-not (Test-Path $keyWin)) {
    # secrets (GitHub の SSH 鍵) を復号できないと活性化が失敗するので、鍵が置かれるまで NixOS 側は触らない
    $pending += "sops の age 鍵を $keyWin に置く"
  } else {
    $wslPath = { param($p) '/mnt/' + $p.Substring(0, 1).ToLower() + ($p.Substring(2) -replace '\\', '/') }
    $repoWsl = & $wslPath (Split-Path (Get-WinhostDir) -Parent)
    $keyWsl = & $wslPath $keyWin
    $flake = "path:$repoWsl#$($cfg.Wsl.FlakeTarget)"
    # age 鍵を WSL 内の root 領域へ写す (nixos/modules/secrets.nix の sops.age.keyFile)
    $sh = "install -d -m 700 /var/lib/sops-nix && install -m 600 '$keyWsl' /var/lib/sops-nix/key.txt"
    & wsl.exe -d $distro -u root -- sh -c $sh
    $before = ((& wsl.exe -d $distro -- whoami 2>$null) | Out-String).Trim()
    # 初回は flakes が既定で無効なことがあるため、NIX_CONFIG で明示して有効にする
    $nixCfg = 'experimental-features = nix-command flakes'
    if ($before -ne $cfg.Wsl.User) {
      # NixOS-WSL の既定ユーザー (nixos) から切り替える初回は、switch ではなく boot で入れて
      # ディストリビューションを止めてから root で一度起動するのが NixOS-WSL の手順
      Write-WinhostLog $log "nixos: first build ($flake), default user $before -> $($cfg.Wsl.User)"
      & wsl.exe -d $distro -u root -- env "NIX_CONFIG=$nixCfg" nixos-rebuild boot --flake $flake 2>&1 |
        ForEach-Object { Write-WinhostLog $log "  $_" }
      if ($LASTEXITCODE -ne 0) { throw "nixos: nixos-rebuild boot failed ($LASTEXITCODE)" }
      & wsl.exe -t $distro | Out-Null
      & wsl.exe -d $distro -u root -- true | Out-Null
      & wsl.exe -t $distro | Out-Null
    } else {
      Write-WinhostLog $log "nixos: switch ($flake)"
      & wsl.exe -d $distro -u root -- env "NIX_CONFIG=$nixCfg" nixos-rebuild switch --flake $flake 2>&1 |
        ForEach-Object { Write-WinhostLog $log "  $_" }
      if ($LASTEXITCODE -ne 0) { throw "nixos: nixos-rebuild switch failed ($LASTEXITCODE)" }
    }
    & wsl.exe --set-default $distro | Out-Null
  }
}

# 7a. 予定のタスクと WSL の unity-open が読むスクリプトを、clone の作業ツリーから決まった置き場へ写す。
# clone を直接読ませると、Worker の開始や後片付けが clone の枝を切り替えたときにスクリプトが消え、次のログオンからタスクが動かなくなる。
# 写すのは、タスクが dot-source する lib.ps1、値の host.psd1、ダイアログ番人の規則、tasks\ の中身、WSL から呼ぶ unity-open.ps1。
# 置き場の中は毎回この一覧にそろえ、clone から消えたものは置き場からも消す
$deploy = Get-WinhostDeployDir
$deployFiles = @('lib.ps1', 'host.psd1', 'dialog-rules.psd1', 'unity-open.ps1') + @(
  Get-ChildItem (Join-Path (Get-WinhostDir) 'tasks') -Filter '*.ps1' | ForEach-Object { "tasks\$($_.Name)" }
)
New-Item -ItemType Directory -Force -Path (Join-Path $deploy 'tasks') | Out-Null
foreach ($f in $deployFiles) { Copy-Item (Join-Path (Get-WinhostDir) $f) (Join-Path $deploy $f) -Force }
Get-ChildItem $deploy -Recurse -File | Where-Object { $deployFiles -notcontains $_.FullName.Substring($deploy.Length + 1) } | Remove-Item -Force
Write-WinhostLog $log "deploy: copied $($deployFiles.Count) files to $deploy"

# 7. タスクスケジューラ: GUI が要るものはサービス (Session 0) ではなく、ログオン時に利用ユーザーの対話セッションで起動する。
# conhost --headless でコンソール窓を出さずに動かす。落ちたらタスク側で起こし直す
$pwsh = (Get-Command pwsh).Source
$user = "$env:USERDOMAIN\$env:USERNAME"
$tasks = @(
  # WSL を常に起こしておく。止まっていると Conductor が SSH で入れない
  @{ Name = 'winhost-wsl-keepalive'; Script = 'wsl-keepalive.ps1'; Delay = 'PT10S' }
  # Unity Editor をプロジェクトを開いた状態で常駐させる。Worker は uloop でこれを操作する
  @{ Name = 'winhost-unity-editor'; Script = 'unity-editor.ps1'; Delay = 'PT30S' }
  # Unity / Hub が出す確認ダイアログを閉じる。他セッションのウィンドウは触れないので対話セッションで動かす
  @{ Name = 'winhost-dialog-watcher'; Script = 'dialog-watcher.ps1'; Delay = 'PT20S' }
  # GitHub Actions ランナー。Editor より後に起こし、Licensing Client を Editor 側に先に立てさせる
  @{ Name = 'winhost-actions-runner'; Script = 'actions-runner.ps1'; Delay = 'PT2M' }
)
foreach ($t in $tasks) {
  # clone ではなく 7a で写した置き場のスクリプトを読ませる
  $scriptPath = Join-Path $deploy "tasks\$($t.Script)"
  $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""
  $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
  $trigger.Delay = $t.Delay
  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
  # 常駐が前提なので実行時間の上限を外し、異常終了したら 1 分おきに起こし直す
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $t.Name -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
}
Write-WinhostLog $log "tasks: registered $($tasks.Name -join ', ')"

# 再起動待ちの印は、最後の起動より新しいときだけ有効。古い印は再起動で用が済んだものなので消す
$marker = Join-Path (Get-WinhostLogDir) 'reboot-required.txt'
if (Test-Path $marker) {
  if ((Get-Item $marker).LastWriteTime -gt (Get-CimInstance Win32_OperatingSystem).LastBootUpTime) { $pending = @('再起動') + $pending }
  else { Remove-Item $marker }
}
if ($pending.Count -gt 0) {
  Write-WinhostLog $log "PENDING: $($pending -join ' / ')"
}
Write-WinhostLog $log '=== apply-user done ==='
