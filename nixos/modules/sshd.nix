{ config, ... }:
let
  username = config.wsl.defaultUser;
in
{
  services.openssh = {
    # Conductor (Quartetto) が SSH で WSL に入って Worker を起動するため、WSL 内に sshd を常駐させる。
    enable = true;
    # WSL は mirrored networking で Windows とポートを共有する。Windows 側の 22 番 (OpenSSH Server) と衝突させないよう 2222 にする。
    # Windows 側の Hyper-V ファイアウォールも同じ番号で開けている (windows/host.psd1 の Wsl.SshPort)。
    ports = [ 2222 ];
    settings = {
      # Tailscale 越しに外から届く口なので、鍵と証明書以外の認証は受け付けない。
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
    # Hub が発行する SSH 証明書を受け入れる (KEY-01)。Mac の quartetto-relay.nix と同じ CA を信頼する。
    extraConfig = ''
      TrustedUserCAKeys /etc/ssh/quartetto_ca.pub
    '';
  };

  # CA の公開鍵は Mac 側と 1 つのファイルを共有し、鍵の差し替え時に片方だけ古くなる事故を防ぐ。
  environment.etc."ssh/quartetto_ca.pub".source = ../../nix-darwin/files/quartetto_ca.pub;

  # 人間が Tailscale 越しに入るための公開鍵。github.com/void2610.keys と同じ一覧を Mac (m1) と共有する。
  users.users.${username}.openssh.authorizedKeys.keys = import ../../nix-darwin/files/human-ssh-public-keys.nix;
}
