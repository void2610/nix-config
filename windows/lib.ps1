# windows/ 配下のスクリプトが共通で使う補助関数。
# 宣言 (host.psd1) の読み込みとログの置き場を 1 箇所にまとめ、各スクリプトで書き方がずれないようにする。
# パスは関数の中で毎回求め、どこから dot-source されても同じ場所を指すようにする

# リポジトリ内の windows/ ディレクトリ。関数の中の $PSScriptRoot はこのファイルの置き場を指す
function Get-WinhostDir { $PSScriptRoot }

# 状態とログは利用ユーザーのホーム直下 (~/.local/state/winhost) に集める。タスクは非表示で動くので、状況はここでしか追えない。
# AppData に置かないのは、パッケージ化されたアプリ (Claude デスクトップなど) から見ると AppData への書き込みが仮想化され、
# タスクが書いた実ファイルと別物に見えてしまうため
function Get-WinhostStateDir {
  $dir = Join-Path $env:USERPROFILE '.local\state\winhost'
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $dir
}

function Get-WinhostLogDir {
  $dir = Join-Path (Get-WinhostStateDir) 'logs'
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $dir
}

function Get-HostConfig {
  Import-PowerShellDataFile (Join-Path (Get-WinhostDir) 'host.psd1')
}

function Write-WinhostLog {
  param([string]$Name, [string]$Message)
  $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  Add-Content -Path (Join-Path (Get-WinhostLogDir) "$Name.log") -Value $line -Encoding utf8
  Write-Host $line
}

# WSL が使える状態か (機能が有効で再起動待ちでない) を返す。未導入だと wsl.exe は案内を出して非 0 で終わる。
# 導入直後は再起動前でも --status が 0 を返し、ディストリビューションの登録が HCS_E_SERVICE_NOT_AVAILABLE で失敗するため、
# apply-admin.ps1 が残す再起動待ちの印が最後の起動より新しい間は使えないとみなす
function Test-WslReady {
  $marker = Join-Path (Get-WinhostLogDir) 'reboot-required.txt'
  if (Test-Path $marker) {
    $lastBoot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    if ((Get-Item $marker).LastWriteTime -gt $lastBoot) { return $false }
  }
  # 機能が「有効」と記録されていても、同時に入った累積更新に処理を潰されると本体 (Host Compute Service) が入らないことがある。
  # その場合も wsl --status は 0 を返すので、WSL2 の VM を起こす vmcompute サービスがあるかで判断する
  if (-not (Get-Service vmcompute -ErrorAction SilentlyContinue)) { return $false }
  $null = & wsl.exe --status 2>&1
  return ($LASTEXITCODE -eq 0)
}

# WSL2 の VM 基盤 (仮想マシン プラットフォーム) の本体が入っているか。apply-admin.ps1 が入れ直すかの判断に使う
function Test-VmPlatformPayload {
  [bool](Get-Service vmcompute -ErrorAction SilentlyContinue)
}

# Unity CLI の実行ファイル。Unity Hub 4 は MSIX になり headless のコマンドが単体の Unity CLI (winget の Unity.CLI) に移ったため、
# その実行エイリアスを使う。MSIX の中の exe は直接起動できない
function Get-UnityCli { Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\unity.exe' }

# 指定ディストリビューションが登録済みかを返す。wsl.exe -l の出力は UTF-16 なので NUL を落としてから見る
function Test-WslDistro {
  param([string]$Name)
  if (-not (Test-WslReady)) { return $false }
  $list = (& wsl.exe -l -q 2>&1 | Out-String).Replace("`0", '')
  return (($list -split "`r?`n") -contains $Name)
}

# ランナーの一覧 (名前と置き場)。1 つ目は既に登録済みの w1 / C:\actions-runner をそのまま使い、2 つ目から番号を付ける
function Get-RunnerSlots {
  param($Config)
  $count = if ($Config.Runner.Count) { [int]$Config.Runner.Count } else { 1 }
  foreach ($i in 1..$count) {
    $suffix = if ($i -eq 1) { '' } else { "-$i" }
    [pscustomobject]@{ Name = "$($Config.Runner.Name)$suffix"; Dir = "$($Config.Runner.Dir)$suffix" }
  }
}

function Get-UnityExe {
  param($Config)
  Join-Path $Config.Unity.EditorRoot "$($Config.Unity.Version)\Editor\Unity.exe"
}
