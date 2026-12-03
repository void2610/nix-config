{ lib, pkgs, ... }:
let
  # nixpkgs の版は Worker の起動に要る remote-control --settings が無いほど古いので、公式の manifest で Mac と同じ版に上げる
  claude-code = pkgs.claude-code.override {
    manifest = lib.importJSON ./claude-code-manifest.zst.json;
  };

  # Windows 側で常駐する Unity Editor を WSL の Worker から操作するための CLI。
  # Editor の uloop は本人だけが開ける Windows の名前付きパイプで待ち受けるため、Linux 版の dispatcher からは届かない。
  # windows/apply-user.ps1 が置く Windows 版 (host.psd1 の Uloop.Dir) を interop で起動する。
  # /mnt/c 配下のカレントディレクトリは Windows のパスに読み替えて渡されるので、プロジェクト内で叩けばそのまま対象が決まる
  uloop = pkgs.writeShellScriptBin "uloop" ''
    exec /mnt/c/Unity/uloop/uloop.exe "$@"
  '';

  # URL を Windows 側の既定ブラウザで開くコマンド。claude / codex のログインなどが BROWSER 経由でブラウザを開く。
  # 以前は wslu の wslview を使っていたが、wslu は開発終了で nixpkgs から消えたため、explorer.exe に渡す最小の代わりを置く。
  # wsl.interop.includePath = false で Windows の PATH は引き継がないので、explorer.exe は絶対パスで呼ぶ
  wslview = pkgs.writeShellScriptBin "wslview" ''
    exec /mnt/c/Windows/explorer.exe "$@"
  '';
in
{
  # Quartetto の Worker として動かすエージェント CLI と、Editor 操作用の uloop を入れる。
  # Mac は Homebrew で claude-code を追っているが、NixOS では Homebrew が無いので nixpkgs 版を使う。
  # w1 の Worker は Claude だけで回すので codex は入れない
  home.packages = [
    claude-code
    uloop
    # Worker が URL を Windows 側で開くときに使う (上の let を参照)
    wslview
    # Quartetto が Worker を起こすとき、lease ごとの設定とフォルダの信頼を python で書く
    pkgs.python3
  ];

  # CLI がブラウザを開くときに見る変数。WSL には既定のブラウザが無いので、Windows 側に渡す wslview を指す
  home.sessionVariables.BROWSER = "wslview";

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
  # Windows 側の IDE が clone に作るファイル。Mac の clone には出ないので、未コミットの変更と見て Worker の起動を止めないよう WSL だけで無視する
  programs.git.ignores = [
    ".vscode/"
    "*.slnx"
  ];

  programs.git.includes = [
    {
      condition = "gitdir:/mnt/c/";
      contents.core = {
        filemode = false;
        # Windows 側の git はシステムの設定で CRLF にして取り出すため、そろえないと全ファイルが変更扱いになる (Linux 側の clone には掛けない)
        autocrlf = true;
      };
    }
  ];
}
