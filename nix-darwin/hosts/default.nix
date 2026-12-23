# 全ホストの定義。差分（ホスト名・ユーザー名・profile・追加モジュール）のみを記述する。
let
  # 書類フォルダの許可が CLI の版ごとに聞き直されないよう、版を含まない決まったパスへ写す CLI の一覧。
  # 入っていない CLI は写さずにログへ 1 行書いて終わるため、入れる台が限られる CLI も同じ一覧に載せる
  homebrewCliFixedPath = import ../modules/homebrew-cli-fixed-path.nix [
    {
      # Claude Code 本体。brewBinary のリンク先がそのまま本体のため wrapper ではない
      name = "claude-code";
      binary = "claude";
      brewBinary = "/opt/homebrew/bin/claude";
      caskDir = "/opt/homebrew/Caskroom/claude-code@latest";
      wrapper = false;
    }
    {
      # Antigravity CLI。brewBinary のリンク先は本体を exec するラッパーで、本体はその 2 つ上の版のフォルダにある
      name = "antigravity-cli";
      binary = "antigravity";
      brewBinary = "/opt/homebrew/bin/agy";
      caskDir = "/opt/homebrew/Caskroom/antigravity-cli";
      wrapper = true;
    }
  ];

  # flake target 名をキーにして、実ホスト名や利用 profile をまとめる。
  hosts = {
    game = {
      hostName = "Macintosh";
      username = "shuya";
      profile = "game";
      extraModules = [
        ../modules/dock-game-dev.nix
        # Unity Hub から起動した Unity Editor が Nix の node 等を見つけられるようにする。
        # GUI アプリは zsh の PATH を継承しないため、launchd レベルで PATH を設定する。
        ../modules/gui-app-path.nix
        # Strix を server と同じ開発用証明書で署名する
        ../modules/apple-development-signing.nix
        # Remote Control のコンピューターとして使うため、Claude デスクトップアプリを常駐させる
        ../modules/claude-desktop.nix
        # Tailscale SSH で外から入れるよう、GUI 版ではなく tailscaled 常駐にする。
        ../modules/tailscale.nix
        # quartetto の SSH 中継エージェント (RL-08)。この Mac の中継名は m5
        ../modules/quartetto-relay.nix
        { quartetto.relay.host = "m5"; }
        # CLI はこの Mac で動かし、Muse の操作だけはログイン済みの w1 に送る
        ../modules/quartetto-runner.nix
        {
          quartetto.runner.muse = {
            host = "w1";
            sshHost = "w1";
          };
        }
        # 書類フォルダの許可が CLI の版ごとに聞き直されないよう、版を含まない決まったパスに claude と agy を置く
        homebrewCliFixedPath
        # 人間の Mac から ssh w1 / ssh m1server が追加オプション無しで通る ssh クライアント設定
        ../modules/human-ssh-client.nix
        # リモートからホストの設定を更新できるよう、darwin-rebuild だけをパスワードなしの sudo で許す (FIX-32)
        ../modules/darwin-rebuild-sudo.nix
      ];
    };

    work = {
      hostName = "PCmac24055";
      username = "shuya.izumi";
      profile = "work";
      extraModules = [ ];
    };

    server = {
      hostName = "m1server";
      username = "shuya";
      profile = "server";
      extraModules = [
        # Tailscale SSH を受けるため、GUI 版ではなく tailscaled 常駐にする。
        ../modules/tailscale.nix
        ../modules/power-server.nix
        ../modules/github-runner-server.nix
        # OS を問わない Unity の CI を w1 に先に回し、m1 は w1 が埋まったときと止まったときだけ拾う
        ../modules/github-runner-priority-server.nix
        # runner の Unity は WindowServer が必要なので、コンソールがロック / ログインウィンドウにならないよう固定する。
        ../modules/console-session-server.nix
        # CI の Unity が Licensing Client を spawn して runner の stdio を掴む事故を防ぐため、ログイン時に先に常駐させる
        ../modules/unity-licensing-server.nix
        # Strix を手元の Mac と同じ開発用証明書で署名する
        ../modules/apple-development-signing.nix
        # 無料 Apple ID の署名は 7 日で切れるため、Strix を毎晩ビルドして iPhone に入れ直す
        ../modules/strix-nightly-install-server.nix
        # shinkyo の画面を Cloudflare Tunnel で公開する
        ../modules/cloudflared-server.nix
        # Remote Control のコンピューターとして使うため、Claude デスクトップアプリを常駐させる
        ../modules/claude-desktop.nix
        # quartetto の SSH 中継エージェント (RL-08)。この Mac の中継名は m1
        ../modules/quartetto-relay.nix
        { quartetto.relay.host = "m1"; }
        # 書類フォルダの許可が CLI の版ごとに聞き直されないよう、版を含まない決まったパスに claude と agy を置く
        homebrewCliFixedPath
        # 人間の Mac から ssh w1 / ssh m1server が追加オプション無しで通る ssh クライアント設定
        ../modules/human-ssh-client.nix
        # m5 など別の Mac から m1 に鍵で入れるよう、w1 と同じ公開鍵を sshd に登録する (server 専用)
        ../modules/human-ssh-server.nix
        # SSH からも中継を呼べるよう、server のクライアント設定を独立させる。
        ../modules/quartetto-relay-client.nix
        # MCP クライアントの接続状態によらず、リソースの使用量と停滞を観測する。
        ../modules/quartetto-monitor.nix
        # w1 の Windows 本体に管理者として入る名前 (w1-win)。管理作業中に UAC の画面で止まらないようにする
        ../modules/w1-win-ssh.nix
        # リモートからホストの設定を更新できるよう、darwin-rebuild だけをパスワードなしの sudo で許す (FIX-32)
        ../modules/darwin-rebuild-sudo.nix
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
        ../modules/homebrew.nix
      ]
      ++ cfg.extraModules;

      networking.hostName = cfg.hostName;
      system.primaryUser = cfg.username;

      # primaryUser から Home Manager 側の homeDirectory も導出するため、
      # darwin 側でユーザー情報を明示しておく。
      users.users.${cfg.username} = {
        name = cfg.username;
        home = "/Users/${cfg.username}";
      };
    };
}
