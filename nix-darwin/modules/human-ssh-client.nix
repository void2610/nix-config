# 人間の Mac (m1 / m5) から `ssh w1` と `ssh m1server` を追加オプション無しで通すための ssh クライアント設定。
# ~/.ssh/config は sops の秘密 (ssh_config) で上書きされるため、w1-win-ssh.nix と同じく ssh 全体設定のドロップインに書く。
{ config, ... }:
let
  homeDir = config.users.users.${config.system.primaryUser}.home;
in
{
  environment.etc."ssh/ssh_config.d/080-human-hosts.conf".text = ''
    # w1 の WSL (NixOS)。Windows 側の 22 番は別の口なので、WSL の sshd がある 2222 番を指す
    Host w1
      HostName w1
      Port 2222
      User shuya
      # GitHub に登録済みの鍵。w1 / m1 の公開鍵一覧に入っている
      IdentityFile ${homeDir}/.ssh/id_github_rsa

    # m1 (server)。Tailscale の名前で、同じ鍵で入る
    Host m1server
      HostName m1server
      User shuya
      IdentityFile ${homeDir}/.ssh/id_github_rsa
  '';
}
