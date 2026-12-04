# Windows 本体の OpenSSH Server を host.psd1 の OpenSsh に収束させる。何度流しても同じ状態になるよう冪等に書く。
# apply-admin.ps1 から呼ぶほか、単独でも流せるようにしておく。apply-admin.ps1 は wsl --update まで流すため、
# WSL の Worker が動いている最中に OpenSSH だけを入れたいとき (w1-admin-setup.cmd) に WSL を止めずに済む。
# 呼ぶ側が Windows PowerShell 5.1 でも pwsh -File で起こすので PowerShell 7 で動く前提だが、7 だけの書き方は使わずにおく
param()

. (Join-Path $PSScriptRoot 'lib.ps1')

# 非昇格で起動されたら自分を昇格して起動し直す。ここで UAC の確認が 1 回出る
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  $p = Start-Process pwsh -Verb RunAs -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  $p.WaitForExit()
  exit $p.ExitCode
}

$cfg = Get-HostConfig
$ssh = $cfg.OpenSsh
$log = 'apply-openssh'
Write-WinhostLog $log '=== apply-openssh start ==='

# 1. 本体: Windows の任意の機能 (OpenSSH.Server) として入れる。Microsoft が Windows Update で面倒を見る版を使うため winget の Preview 版は使わない
$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
if ($cap.State -ne 'Installed') {
  Write-WinhostLog $log "openssh: installing $($cap.Name)"
  Add-WindowsCapability -Online -Name $cap.Name | Out-Null
  Write-WinhostLog $log "openssh: installed $((Get-WindowsCapability -Online -Name $cap.Name).State)"
} else {
  Write-WinhostLog $log "openssh: $($cap.Name) already installed"
}

# 2. 既定のシェル: sshd が読むレジストリの値。鍵で入った後の命令を PowerShell 7 で受ける
if (Test-Path $ssh.DefaultShell) {
  New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $ssh.DefaultShell -Type String
  Write-WinhostLog $log "openssh: default shell $($ssh.DefaultShell)"
}

# 3. サービス: 再起動後も自動で立つようにする。sshd_config は初回の起動で作られるので、設定を書く前に一度起こす
Set-Service -Name sshd -StartupType Automatic
if ((Get-Service sshd).Status -ne 'Running') { Start-Service sshd }
$configDir = Join-Path $env:ProgramData 'ssh'
$configPath = Join-Path $configDir 'sshd_config'

# 4. sshd_config: 鍵と証明書だけで入らせ、番号を宣言に揃える。既定の Match Group administrators の区画
# (管理者は administrators_authorized_keys を読む) は残したいので、Match より前の全体の区画に、決まった印で囲んだ行を差し込む
$changed = $false
$begin = '# BEGIN winhost (windows/apply-openssh.ps1)'
$end = '# END winhost'
$block = @(
  $begin
  "Port $($ssh.Port)"
  # Tailscale 越しに外から届く口なので、パスワードでは入らせない (WSL の sshd と同じ方針)
  'PasswordAuthentication no'
  'KbdInteractiveAuthentication no'
  'PubkeyAuthentication yes'
  $end
) -join "`n"
$text = (Get-Content -Raw -Path $configPath) -replace "`r`n", "`n"
# 前回差し込んだ区画を外してから入れ直す。宣言が変わっても同じ形に収束させるため
$text = [regex]::Replace($text, "(?s)$([regex]::Escape($begin)).*?$([regex]::Escape($end))\n?", '')
# 既定の設定の Port・PasswordAuthentication は注釈のままだが、念のため有効な行があれば注釈にして、差し込んだ行だけを効かせる
$text = [regex]::Replace($text, '(?m)^(Port|PasswordAuthentication|KbdInteractiveAuthentication|PubkeyAuthentication)\s', '#$1 ')
$text = "$block`n$text"
$current = (Get-Content -Raw -Path $configPath) -replace "`r`n", "`n"
if ($text -ne $current) {
  [IO.File]::WriteAllText($configPath, $text, (New-Object Text.UTF8Encoding($false)))
  $changed = $true
  Write-WinhostLog $log 'openssh: sshd_config updated'
}

# 5. 管理者の公開鍵: 管理者グループの利用者は ~/.ssh/authorized_keys ではなくこのファイルを読む (既定の sshd_config の Match の区画)。
# 宣言の鍵に加え、Hub の CA が署名した証明書を cert-authority の行で受け入れる。CA の公開鍵は WSL・Mac と同じファイルを読む
$caPath = Join-Path (Split-Path (Get-WinhostDir) -Parent) 'nix-darwin\files\quartetto_ca.pub'
$lines = @($ssh.AuthorizedKeys)
if (Test-Path $caPath) {
  $ca = (Get-Content -Raw -Path $caPath).Trim()
  $lines += "cert-authority,principals=`"$($ssh.CaPrincipals)`" $ca"
} else {
  Write-WinhostLog $log "openssh: CA not found at $caPath (certificates are not accepted)"
}
$keysPath = Join-Path $configDir 'administrators_authorized_keys'
$keysText = ($lines -join "`n") + "`n"
$keysCurrent = if (Test-Path $keysPath) { (Get-Content -Raw -Path $keysPath) -replace "`r`n", "`n" } else { '' }
if ($keysText -ne $keysCurrent) {
  [IO.File]::WriteAllText($keysPath, $keysText, (New-Object Text.UTF8Encoding($false)))
  Write-WinhostLog $log "openssh: administrators_authorized_keys written ($($lines.Count) entries)"
}
# sshd は Administrators と SYSTEM 以外が書けるファイルを無視するので、継承を切ってその 2 つだけにする (SID で指し、日本語の名前に依らない)
& icacls.exe $keysPath /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
Write-WinhostLog $log "openssh: administrators_authorized_keys acl exit=$LASTEXITCODE"

# 6. ファイアウォール: 機能の導入で作られる既定の規則は全アドレスに開くので止め、Tailscale のアドレスからだけ受ける規則に置き換える
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
$ruleName = "winhost-openssh-$($ssh.Port)"
$rule = Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue
if ($rule) {
  Set-NetFirewallRule -Name $ruleName -Enabled True -Direction Inbound -Action Allow -Profile Any `
    -Protocol TCP -LocalPort $ssh.Port -RemoteAddress $ssh.AllowFrom
} else {
  New-NetFirewallRule -Name $ruleName -DisplayName "Windows OpenSSH ($($ssh.Port), Tailscale only)" -Enabled True `
    -Direction Inbound -Action Allow -Profile Any -Protocol TCP -LocalPort $ssh.Port -RemoteAddress $ssh.AllowFrom | Out-Null
}
Write-WinhostLog $log "firewall: $ruleName ok (from $($ssh.AllowFrom))"

# 7. 設定を読み直させる。sshd は設定を起動時にしか読まないので、変わったときだけ起こし直す
if ($changed) { Restart-Service sshd }
$svc = Get-Service sshd
Write-WinhostLog $log "openssh: sshd $($svc.Status) ($($svc.StartType))"
Write-WinhostLog $log '=== apply-openssh done ==='
