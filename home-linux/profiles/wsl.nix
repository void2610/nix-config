{ pkgs, ... }:
let
  # Windows 側で常駐する Unity Editor を WSL の Worker から操作するための CLI。
  uloopCli = import ../../pkgs/uloop-cli.nix { inherit pkgs; };
in
{
  # Quartetto の Worker として動かすエージェント CLI と、Editor 操作用の uloop を入れる。
  # Mac は Homebrew で claude-code を追っているが、NixOS では Homebrew が無いので nixpkgs 版を使う
  home.packages = with pkgs; [
    claude-code
    codex
    uloopCli
    # wslview などの WSL 補助コマンド。Worker が URL やファイルを Windows 側で開くときに使う
    wslu
  ];

  programs.ssh = {
    # sops で配る ssh_config は Mac 向けなので、WSL では Home Manager で GitHub 接続だけを書く。
    enable = true;
    # Home Manager の既定値の自動挿入は将来廃止されるため、使う項目だけを明示する。
    enableDefaultConfig = false;
    matchBlocks = {
      # home-linux/modules/git.nix の insteadOf が git@github.com: を git@github: に向けるため、その別名を定義する。
      github = {
        hostname = "github.com";
        user = "git";
        identityFile = "~/.ssh/id_github_rsa";
        identitiesOnly = true;
      };
      # gh や flake の git+ssh 入力は github.com を直接指すので、同じ鍵を使わせる。
      "github.com" = {
        user = "git";
        identityFile = "~/.ssh/id_github_rsa";
        identitiesOnly = true;
      };
    };
  };

  # Unity プロジェクトは Windows 側 (NTFS) に置き、WSL からは /mnt/c 経由で触る。
  # drvfs では実行ビットが Windows 側の git と食い違い、全ファイルが変更扱いになるため、その配下でだけ filemode を無視する
  programs.git.includes = [
    {
      condition = "gitdir:/mnt/c/";
      contents.core.filemode = false;
    }
  ];
}
