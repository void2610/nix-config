{ config, pkgs, ... }:
let
  username = config.wsl.defaultUser;
in
{
  wsl = {
    # WSL 上で NixOS を起動するための init・wsl.conf 生成を有効にする。
    enable = true;
    # Windows 側の PATH を引き継ぐと、コマンド探索のたびに /mnt/c を走査して補完やシェル起動が極端に遅くなるため切る。
    # wslpath や cmd.exe などの相互運用自体は残るので、Windows 側の Unity へパスを渡すのには困らない。
    interop.includePath = false;
  };

  nix.settings = {
    # flake で nixos-rebuild するため、flakes と新 CLI を有効にする。
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # 利用ユーザーからも substituter やビルドを扱えるようにし、devShell などで root を要求されないようにする。
    trusted-users = [
      "root"
      username
    ];
  };

  # Mac 側と時刻表記を揃え、ログや Quartetto の報告の時刻が食い違わないようにする。
  time.timeZone = "Asia/Tokyo";

  # home-linux の設定は zsh 前提なので、ログインシェルも zsh にする。
  programs.zsh.enable = true;
  users.users.${username}.shell = pkgs.zsh;

  # Antigravity CLI (agy) や npm 経由の配布バイナリは FHS の動的リンカを前提にしているため、NixOS でもそのまま動くようにする。
  programs.nix-ld.enable = true;

  # sudo なしで最低限の取得作業ができるよう、clone と疎通確認に使うコマンドだけはシステム側に置く。
  environment.systemPackages = with pkgs; [
    git
    curl
    wget
  ];

  # 初回導入した NixOS-WSL のリリースに合わせる。状態を持つサービスの移行判定に使うので、後から上げない。
  system.stateVersion = "26.05";
}
