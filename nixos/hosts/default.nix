# NixOS ホストの定義。差分（system・ホスト名・ユーザー名・profile・追加モジュール）のみを記述する。
let
  # flake target 名をキーにして、実ホスト名や利用 profile をまとめる。
  hosts = {
    # Windows デスクトップ (i7-9700K / RTX 2070) の WSL2。Quartetto のワーカーとして使う。
    # Windows 側 (Unity Editor・CI ランナー・タスクスケジューラ) は windows/ 配下で宣言する。
    wsl = {
      system = "x86_64-linux";
      # Windows のコンピューター名 (windows/host.psd1 の ComputerName) と揃え、Tailscale 名と取り違えないようにする。
      hostName = "w1";
      # Quartetto の CA 証明書の principal と Mac 側 (server / game) のユーザー名を揃えるため shuya にする。
      username = "shuya";
      profile = "wsl";
      # m1 の Conductor が止まったときの控え
      extraModules = [
        ../modules/quartetto-conductor.nix
        ../modules/quartetto-relay.nix
      ];
    };
  };
in
{
  inherit hosts;

  # 各ホスト共通のベース module に、ホスト固有値だけを注入する。
  moduleFor =
    configName:
    let
      cfg = hosts.${configName};
    in
    { ... }:
    {
      imports = [
        ../modules/base.nix
        ../modules/sshd.nix
        ../modules/secrets.nix
      ]
      ++ cfg.extraModules;

      networking.hostName = cfg.hostName;

      # WSL のログイン時に入るユーザー。NixOS-WSL の既定 (nixos) から切り替える。
      wsl.defaultUser = cfg.username;

      # 利用ユーザーを宣言する。sudo は NixOS-WSL の既定どおりパスワードなしで通る (パスワード自体を持たないため)。
      users.users.${cfg.username} = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        # Quartetto の Worker は systemd --user の unit で常駐する。ssh が切れてもユーザーの systemd を止めない
        linger = true;
      };
    };
}
