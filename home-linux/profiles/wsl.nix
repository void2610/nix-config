{ lib, pkgs, ... }:
let
  # nixpkgs の版は Worker の起動に要る remote-control --settings が無いほど古いので、公式の manifest で Mac と同じ版に上げる
  claude-code = pkgs.claude-code.override {
    manifest = lib.importJSON ./claude-code-manifest.zst.json;
  };

  # Windows 側の利用ユーザーのホーム。liminal のトークンと、apply-user.ps1 がスクリプトを写す置き場 (lib.ps1 の Get-WinhostDeployDir) がここの下にある。
  # w1 の Windows のユーザー名 (izumi) は WSL のユーザー名 (shuya) と違うので、決め打ちで持つ
  winHome = "/mnt/c/Users/izumi";

  # /mnt/<ドライブ>/... を Windows のパス (C:\...) に直すシェル関数。NixOS-WSL には wslpath が無いので自前で持つ
  toWinPath = ''
    to_win_path() {
      local p="$1" d
      case "$p" in
        /mnt/?/*|/mnt/?) d="''${p:5:1}"; p="''${p:6}"; printf '%s:%s\n' "''${d^^}" "''${p//\//\\}" ;;
        *) echo "Windows 側 (/mnt/<ドライブ>/...) のパスではありません: $p" >&2; return 1 ;;
      esac
    }
  '';

  # cwd から上へ ProjectSettings/ProjectVersion.txt を持つディレクトリ (Unity プロジェクトの根) を探すシェル関数。
  # unity-open と liminal が、プロジェクトの中のどこで叩かれても同じ根を対象にするために使う
  findUnityProject = ''
    find_unity_project() {
      local d
      d="$(pwd -P)"
      while [ "$d" != "/" ]; do
        if [ -f "$d/ProjectSettings/ProjectVersion.txt" ]; then echo "$d"; return 0; fi
        d="$(dirname "$d")"
      done
      return 1
    }
  '';

  # Windows の PowerShell を、フルパス無しで呼べるようにする。
  # wsl.interop.includePath = false (nixos/modules/base.nix) で Windows の PATH を引き継がないため、そのままでは powershell.exe が見つからない。
  # Windows の PATH をまるごと足すと探索が遅くなるので、使うものだけを名前を変えずに包む
  powershell = pkgs.writeShellScriptBin "powershell.exe" ''
    exec /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe "$@"
  '';
  # PowerShell 7 (winget の Microsoft.PowerShell、apply-admin.ps1 が入れる)。windows/ のスクリプトは #Requires -Version 7 なのでこちらで流す
  pwsh = pkgs.writeShellScriptBin "pwsh.exe" ''
    exec "/mnt/c/Program Files/PowerShell/7/pwsh.exe" "$@"
  '';

  # Windows 側で常駐する Unity Editor を WSL の Worker から操作するための CLI。
  # Editor の uloop は本人だけが開ける Windows の名前付きパイプで待ち受けるため、Linux 版の dispatcher からは届かない。
  # windows/apply-user.ps1 が置く Windows 版 (host.psd1 の Uloop.Dir) を interop で起動する。
  # /mnt/c 配下のカレントディレクトリは Windows のパスに読み替えて渡されるので、プロジェクト内で叩けばそのまま対象が決まる。
  # uloop V2 のプロジェクト (uLoopMCP 2.x) では dispatcher が Windows 側の npm.cmd で uloop-cli を起こすので、
  # apply-user.ps1 が置く Windows 版の Node (host.psd1 の Node.Dir) を Windows 側の Path の先頭に入れて渡す。
  # interop は WSL の起動時の Windows の環境を引き継ぐだけで、後から利用ユーザーの Path に足した Node は見えないため、
  # WSLENV で Path を丸ごと渡す (Linux の PATH とは別の名前なので Linux 側には影響しない)。
  # npm.cmd は cmd.exe で、npx の取得は git ではなく npm の registry で動くので、Windows の基本の場所と Git だけを並べる
  uloop = pkgs.writeShellScriptBin "uloop" ''
    export Path='C:\Unity\node;C:\Windows\System32;C:\Windows;C:\Windows\System32\Wbem;C:\Windows\System32\WindowsPowerShell\v1.0;C:\Program Files\Git\cmd'
    export WSLENV="''${WSLENV:+$WSLENV:}Path"
    exec /mnt/c/Unity/uloop/uloop.exe "$@"
  '';

  # Unity プロジェクトを w1 の Windows 側の Editor で開く命令 (引数無しなら cwd のプロジェクト、あればそのディレクトリ)。
  # apply-user.ps1 が写した unity-open.ps1 を PowerShell 7 で起こす。中で ShellExecute を通さずに Editor を起こすので、
  # UPM が git を見つけられない問題 (windows/lib.ps1 の Start-UnityEditor を参照) を避けられる。同じプロジェクトが開いていれば何もしない
  unity-open = pkgs.writeShellScriptBin "unity-open" ''
    set -euo pipefail
    ${toWinPath}
    ${findUnityProject}
    if [ $# -gt 0 ]; then cd "$1"; fi
    root="$(find_unity_project)" || { echo "Unity プロジェクトの中で叩くか、プロジェクトのディレクトリを渡してください" >&2; exit 1; }
    win="$(to_win_path "$root")"
    script='C:\Users\izumi\.local\share\winhost\unity-open.ps1'
    if [ ! -f "${winHome}/.local/share/winhost/unity-open.ps1" ]; then
      echo "unity-open.ps1 がありません。Windows 側で windows/apply-user.ps1 を流してください" >&2; exit 1
    fi
    # 出力は CRLF で返るので、WSL 側の読み手 (Worker) に合わせて LF にそろえる
    "/mnt/c/Program Files/PowerShell/7/pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "$script" -ProjectPath "$win" | tr -d '\r'
  '';

  # LiminalPalette の CLI (liminal)。Mac と同じく、プロジェクトの PackageCache に同梱される CLI (Tools~/liminal/liminal) をそのまま使う。
  # 同梱の CLI は Python 3 の標準ライブラリだけで動き、Editor の HTTP API (127.0.0.1) を叩く。mirrored networking で WSL からも届く。
  # WSL から使うときに合わないところを、この包みで埋める:
  #   - トークン: Editor は Windows 側の ~/.liminal-palette/token に書くので、LP_TOKEN が無ければそこから読ませる
  #   - プロジェクトの照合: CLI は cwd を /mnt/c/... のまま Editor の projectPath (C:/...) と比べて食い違うので、
  #     --project が無ければ LP_PROJECT に Windows 側の形を入れ、cwd のプロジェクトの Editor に当てる
  #   - ポート: 上の照合を Windows の形で渡すと、CLI はプロジェクトの ProjectSettings/LiminalPalette.json の固定ポートを読めないので、
  #     --port / --base-url / --mode が無ければその port (Editor 用) を --port で渡す。--mode runtime などを指定したときは CLI の自動探索に任せる
  liminal = pkgs.writeShellScriptBin "liminal" ''
    set -euo pipefail
    ${toWinPath}
    ${findUnityProject}
    root="$(find_unity_project)" || { echo "liminal は Unity プロジェクトの中で叩いてください (同梱の CLI をプロジェクトの PackageCache から探すため)" >&2; exit 1; }
    cli="$(ls -1d "$root"/Library/PackageCache/com.void2610.liminal-palette@*/Tools~/liminal/liminal 2>/dev/null | head -n1 || true)"
    if [ -z "$cli" ]; then
      echo "liminal の CLI が $root/Library/PackageCache に見つかりません。先に unity-open で Editor を開き、パッケージを解決させてください" >&2
      exit 1
    fi
    if [ -z "''${LP_TOKEN:-}" ] && [ -f "${winHome}/.liminal-palette/token" ]; then
      LP_TOKEN="$(tr -d '\r\n' < "${winHome}/.liminal-palette/token")"
      export LP_TOKEN
    fi
    explicit_project=0; explicit_port=0
    for a in "$@"; do
      case "$a" in
        --project|--project=*) explicit_project=1 ;;
        --port|--port=*|--base-url|--base-url=*|--mode|--mode=*) explicit_port=1 ;;
      esac
    done
    if [ "$explicit_project" = 0 ] && [ -z "''${LP_PROJECT:-}" ]; then
      # Editor の /health は projectPath を C:/Users/... (スラッシュ区切り) で返す
      w="$(to_win_path "$root")"
      export LP_PROJECT="''${w//\\//}"
    fi
    extra=()
    cfg="$root/ProjectSettings/LiminalPalette.json"
    if [ "$explicit_port" = 0 ] && [ -f "$cfg" ]; then
      port="$(${pkgs.python3}/bin/python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get("port"); print(v if isinstance(v,int) else "")' "$cfg" 2>/dev/null || true)"
      if [ -n "$port" ]; then extra=(--port "$port"); fi
    fi
    exec ${pkgs.python3}/bin/python3 "$cli" "''${extra[@]}" "$@"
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
    # Windows の PowerShell をフルパス無しで呼ぶための包み (上の let を参照)
    powershell
    pwsh
    # Unity プロジェクトを Windows 側の Editor で開く命令と、LiminalPalette の CLI (上の let を参照)
    unity-open
    liminal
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
