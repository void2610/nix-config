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

  # 人間が Tailscale 越しに入るための公開鍵。github.com/void2610.keys と同じものを置く。
  users.users.${username}.openssh.authorizedKeys.keys = [
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC94HxMTYyvTtGbNK8QZ8rGEa1aByeaHDxGZMGoVSoULHb9uQepL0f8NaTd6nbsmU0z54fEvWfDZ/45qoTuYfsizOPTfU5lHELBMrejVEkvmMRq4PM/8fA0Uw7QwYKH6Z+DyiEp6lYJ8Sp4TJmvgIVJagppAKahCAeTwNXalH5t4cLHtHeN7i2K9HL4rD5BcYcT6eBCENyZjXiDAzn9VrBXmoPUIxAoIdKfEutorTVRp1htNMxeI3WppNd0AYHO7G97k3oZhcFlhiJ/N9mO4n+jgW7zX2MY6azJwjqJz0lKM+vhInPJBSKReVD8khd5Wq8uGxBL0gI3H2d8Cqf1H17rjrnWIzi9VK6U0sThB9p2bK3/1gjJVaFIalx5tdL2cSgEZoqeeEu9jcZpWSJAo925ZqXbCFcFrvmnnqlPWPTgV/t8r9hOv20CwujmTKK3ugFpd/kocZqqVNId+HsuX/8jwObIVsMBJ3Rbg22ZHfG75gGyi+SYNyljFWtL5pRXTnM="
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICG+MrUfqhN3jNVj/+E6h8AAPQRBqkQd6CfH/uTwhsIu"
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCNSORoWHn1wTWVjgfl2qvSyEBEr8dMz/Vb6NaiZzaOr9WlRWLQJvukmD4BjVE7i7EwIbDdm5+Wyv0jAbIgPIA6T9cwL2EZSIPbEh4MYIR7VIlN1wwzRmRTZwV5DtAo4HWEhQ2yOKjVO5irHqxzFiRveV9jgqDTj9usS8aVA/EmQnkD47geh2/UBfDFwzTbCgp9sDgMAScG1IDJtTD8asb82SgxYVba5D67tMAqhIzWmrxilVHf04dcQ3K76yP0eYjhxFvIPLXxBi+DwNaTnUWIJGPCyc4yVEx7uJQ78MXnJefgb2s0+fdgFSYvDc9e4zNmrZL+EDg3isowNHMooDnvslmHKo/I1wSJJAUZloPx4xbNwIyjVf+Qp6iAdLmCVpL+vs6hR/H9lTUCiBPNNqGBYlESFDZ2ne58yjV1EWlN/qNsg2+6fo7wFyjpq0myQjXVH3fU2biC4VQWBHoj2FTxramkB2JFnbP1UqOqMnmibhhrmdeQIkOZzd5tbOkpv9s="
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM5SDsddSxs+cB2RYRg34c07rY+jjCgyFXx7t2rkut/9"
  ];
}
