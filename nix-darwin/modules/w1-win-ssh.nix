# m1 から w1 の Windows 本体 (OpenSSH Server、22 番) へ入るための SSH の名前。
# w1 の WSL (2222 番、ssh://shuya@w1:2222) とは別の口で、管理者のアカウント (izumi) に鍵で入ると最初から昇格したセッションになるため、
# UAC の「はい」を押せない遠隔からでも管理者の作業を流せる (windows/apply-openssh.ps1)。
{ ... }:
{
  # ~/.ssh/config は sops の ssh_config で上書きされるため、quartetto-relay-client.nix の中継の区画と同じく ssh の全体設定のドロップインに書く
  environment.etc."ssh/ssh_config.d/070-w1-win.conf".text = ''
    # 名前は Tailscale の w1 を指す。WSL へ入る ssh://shuya@w1:2222 には手を入れない
    Host w1-win
      HostName w1
      Port 22
      # Windows の利用者名。WSL の shuya とは別。鍵と Hub の証明書は w1 の administrators_authorized_keys が受け入れる
      User izumi
  '';
}
