# クラウドのセッションにはバイパスのモードがないため、Conductor を m1 のローカルで常駐させる (設計正典 R-37、FIX-32)。
# m1 (server) 専用で、sops のトークンと中継名を持つ quartetto-relay.nix が前提。
{
  config,
  lib,
  pkgs,
  quartettoQtRelay,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  relay = config.quartetto.relay;
  # Conductor の作業フォルダ。CM-04 で quartetto のセッションだけ mod が有効になる
  repoDir = "${homeDir}/Documents/GitHub/quartetto";
  # Hub への認証は中継エージェントと同じ自ホストのトークンを使い、新しい秘密を増やさない (FIX-32 (2))
  tokenPath = config.sops.secrets."quartetto_relay_token_${relay.host}".path;
  logPath = "${homeDir}/Library/Logs/quartetto-conductor.log";
  # remote-control がフォルダごとに最後のセッションを記録する場所 (~/.claude/projects/<パスの / を - にしたもの>)
  bridgePointer = "${homeDir}/.claude/projects/${builtins.replaceStrings [ "/" ] [ "-" ] repoDir}/bridge-pointer.json";
  # つなぎ直しを試したセッションと、続けて失敗した回数と、試した時刻
  resumeState = "${homeDir}/.local/share/quartetto/conductor-resume";

  # 信頼ダイアログが書く値そのもの。無いと remote-control のセッションが信頼の確認で止まる
  trustDefaults = builtins.toJSON {
    allowedTools = [ ];
    mcpContextUris = [ ];
    mcpServers = { };
    enabledMcpjsonServers = [ ];
    disabledMcpjsonServers = [ ];
    hasClaudeMdExternalIncludesApproved = false;
    hasClaudeMdExternalIncludesWarningShown = false;
  };

  # 同期された古い版 (モードと /qt-mode が残る) を止めて marketplace の最新版を動かす。セッションが書き換えられないようストアに置く
  conductorSettings = pkgs.writeText "quartetto-conductor-settings.json" (
    builtins.toJSON {
      enabledPlugins = {
        "quartetto-conductor@synced" = false;
        "quartetto-conductor@quartetto" = true;
      };
      # artifact-archive の mod は Artifact の元を claude-artifacts に置かせるため、そこを Artifact が読める作業フォルダにする
      permissions.additionalDirectories = [ "${homeDir}/Documents/claude-artifacts" ];
    }
  );

  # w1 の控えが引き継いだ印を確かめる。0 は印あり、1 は印なしか w1 に届かない。確かめのため宛先と印の場所を環境変数で差し替えられる
  takeoverCheck = pkgs.writeText "quartetto-conductor-takeover-check.sh" ''
    dest=''${QT_TAKEOVER_SSH_DEST:-shuya@w1}
    port=''${QT_TAKEOVER_SSH_PORT:-2222}
    marker=''${QT_TAKEOVER_MARKER:-.local/state/quartetto/took-over}
    # w1 が止まっていても m1 が起きられるよう、短く待って対話を出さない。届かない (255) ときは印なしとして扱う
    /usr/bin/ssh -p "$port" -i ${homeDir}/.ssh/id_github_rsa \
      -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
      "$dest" "test -e $marker" </dev/null
    [ $? -eq 0 ]
  '';

  # ~/Documents に触るのは macOS の /bin/bash にする。書類フォルダの保護は実行ファイルごとに許可を見るため、
  # 同じ形 (/bin/bash で cd してから claude を exec) で動いている claude-local の LaunchAgent に合わせる
  startScript = pkgs.writeText "quartetto-conductor-start.sh" ''
    log() { echo "$(/bin/date '+%Y-%m-%dT%H:%M:%S%z') $*"; }

    # w1 の控えが動いている間に起こすと Conductor が 2 つになるため、印がある間は起こさず KeepAlive で確かめ直させる
    if /bin/bash ${takeoverCheck}; then
      log "w1 に引き継ぎの印 (took-over) があるため、Conductor を起こさずに待ちます"
      /bin/sleep 180
      exit 0
    fi

    # 再起動の直後は sops-nix がまだトークンを置いていないことがあるため、最大 10 分待つ (FIX-28 と同じ)
    i=0
    while [ ! -s ${tokenPath} ] && [ "$i" -lt 600 ]; do
      /bin/sleep 1
      i=$((i+1))
    done
    if [ ! -s ${tokenPath} ]; then
      log "Hub のトークン (${tokenPath}) が 10 分待っても置かれませんでした"
      exit 1
    fi

    # quartetto のクローンは人間が置く。無い間は KeepAlive の再起動でログを埋めないよう間を置いて終わる
    if [ ! -d ${repoDir}/.git ]; then
      log "${repoDir} に quartetto のクローンがありません"
      /bin/sleep 300
      exit 1
    fi

    # ~/.claude.json は動いている他の claude も書き換えるため、信頼済みなら触らず、書くときは一時ファイルから置き換える
    claude_json=${homeDir}/.claude.json
    [ -f "$claude_json" ] || echo '{}' > "$claude_json"
    if ! ${pkgs.jq}/bin/jq -e --arg p ${repoDir} '.projects[$p].hasTrustDialogAccepted == true' "$claude_json" >/dev/null; then
      tmp="$claude_json.quartetto-conductor.$$"
      if ${pkgs.jq}/bin/jq --arg p ${repoDir} --argjson d '${trustDefaults}' \
        '.projects[$p] = ((.projects[$p] // $d) + {hasTrustDialogAccepted: true})' \
        "$claude_json" > "$tmp"; then
        /bin/chmod 600 "$tmp"
        /bin/mv "$tmp" "$claude_json"
        log "${repoDir} を信頼済みにしました"
      else
        /bin/rm -f "$tmp"
        log "~/.claude.json を読めず、信頼を書けませんでした"
        exit 1
      fi
    fi

    # marketplace の取得は GitHub への接続が要るため、quartetto-worker の導入 (quartetto-relay.nix) と同じく失敗したら間を置いてやり直す
    # 書類フォルダの許可を版ごとに聞き直されないよう、claude-code-fixed-path.nix が置く版を含まない決まったパスから動かす
    claude=${homeDir}/.local/libexec/claude-code/claude
    # 写しがまだ無い初回の起動でも止まらないよう、Homebrew の claude で動かす
    [ -x "$claude" ] || claude=/opt/homebrew/bin/claude
    plugin=quartetto-conductor@quartetto
    installed() {
      "$claude" plugin list --json 2>/dev/null |
        ${pkgs.jq}/bin/jq -e --arg id "$plugin" '[.. | objects | select(.id? == $id and .scope? == "user")] | length > 0' >/dev/null
    }
    refreshed=0
    for attempt in 1 2 3 4 5; do
      if "$claude" plugin marketplace list 2>/dev/null | /usr/bin/grep -q "quartetto"; then
        "$claude" plugin marketplace update quartetto >/dev/null 2>&1 && refreshed=1
      else
        "$claude" plugin marketplace add void2610/quartetto >/dev/null 2>&1 && refreshed=1
      fi
      [ "$refreshed" = 1 ] && break
      /bin/sleep 30
    done
    # 入れ直しは同じ Mac で動いている claude から $.tool.register のツールを外すため、起動のやり直しのたびには行わない
    installed_sha() {
      ${pkgs.jq}/bin/jq -r --arg id "$plugin" '.plugins[$id][]? | select(.scope == "user") | .gitCommitSha // empty' \
        ${homeDir}/.claude/plugins/installed_plugins.json 2>/dev/null
    }
    marketplace_sha() {
      ${pkgs.git}/bin/git -C ${homeDir}/.claude/plugins/marketplaces/quartetto rev-parse HEAD 2>/dev/null
    }
    if [ "$refreshed" = 1 ] && installed && [ -n "$(marketplace_sha)" ] && [ "$(installed_sha)" = "$(marketplace_sha)" ]; then
      :
    elif [ "$refreshed" = 1 ]; then
      # plugin.json の version が変わらないため plugin update は新しいコミットを取らない。入れ直して最新にする
      if installed; then "$claude" plugin uninstall "$plugin" --scope user >/dev/null 2>&1; fi
      "$claude" plugin install "$plugin" --scope user >/dev/null 2>&1 || log "$plugin を入れられませんでした"
    else
      log "marketplace quartetto を取得できず、入っている $plugin のまま起動します"
    fi
    # ガードの無い Conductor を bypassPermissions で動かさないよう、最新版が無ければ起動しない
    if ! installed; then
      log "$plugin が入っていないため、Conductor を起動しません"
      exit 1
    fi
    # 起動し直しで会話と文脈を失わないよう、前回のセッションにつなぎ直す。新しいセッションは、つなぎ直せないときだけ作る
    sid=$(${pkgs.jq}/bin/jq -r '.sessionId // empty' ${bridgePointer} 2>/dev/null)
    if [ -n "$sid" ]; then
      # 止めた前の remote-control がフォルダを離すまで数分かかることがあり、その間の起動の失敗はつなぎ直しの失敗に数えない
      prev_pid=$(${pkgs.jq}/bin/jq -r '.pid // empty' ${bridgePointer} 2>/dev/null)
      if [ -n "$prev_pid" ] && [ "$prev_pid" != "$$" ] && /bin/ps -p "$prev_pid" -o command= 2>/dev/null | /usr/bin/grep -q "remote-control"; then
        log "前の Conductor (pid $prev_pid) がまだ動いているため、止まるのを待ちます"
        /bin/sleep 30
        exit 1
      fi
      last_sid="" fails="" last_at=""
      read -r last_sid fails last_at 2>/dev/null < ${resumeState}
      now=$(/bin/date +%s)
      # 5 分もたずに落ちた起動は、つなぎ直しの失敗とみなす (アーカイブ済み・見つからない・Hub に届かない)
      if [ "$last_sid" = "$sid" ] && [ $((now - ''${last_at:-0})) -lt 300 ]; then
        fails=$((''${fails:-0} + 1))
      else
        fails=0
      fi
      if [ "$fails" -ge 3 ]; then
        /bin/mv ${bridgePointer} "${bridgePointer}.bak-$now"
        /bin/rm -f ${resumeState}
        log "セッション $sid に 3 回続けてつなぎ直せなかったため、記録を退避して新しいセッションを作ります"
        sid=""
      else
        echo "$sid $fails $now" > ${resumeState}
      fi
    fi

    # bash 自身は書類フォルダの中身を読めない (LaunchAgent で ls が Operation not permitted) ため、cd は claude に置き換わる直前に行う
    cd ${repoDir} || exit 1
    if [ -n "$sid" ]; then
      log "前回のセッション $sid につなぎ直します"
      # 記録が 4 時間より古いと失敗する --continue は使わない。環境が期限切れだと本体が新しいセッションを作るため名前も渡す
      exec "$claude" remote-control --permission-mode bypassPermissions --session-id "$sid" --name Conductor --settings ${conductorSettings}
    fi
    log "Conductor を新しいセッションで起動します"
    # --spawn session が無いと人間のアプリにフォルダが出ず、セッションを始められない
    exec "$claude" remote-control --permission-mode bypassPermissions --spawn session --name Conductor --settings ${conductorSettings}
  '';
in
{
  launchd.user.agents.quartetto-conductor = {
    serviceConfig = {
      # 起動前にトークンとクローンを待ち、フォルダの信頼を書いてから claude に置き換わる
      ProgramArguments = [
        "/bin/bash"
        "${startScript}"
      ];
      # ログイン時に Conductor を立ち上げる
      RunAtLoad = true;
      # Conductor は人間の唯一の窓口なので、落ちたら launchd が起こし直す
      KeepAlive = true;
      # 起動直後に落ち続けたときに再起動が詰まらないよう間隔を空ける
      ThrottleInterval = 30;
      # claude CLI の認証は GUI セッションのキーチェーンにあるため、ログイン済みの画面でだけ動かす (V-06)
      LimitLoadToSessionType = "Aqua";
      # 人間と対話する常駐なので、バックグラウンド扱いの資源制限をかけさせない
      ProcessType = "Interactive";
      EnvironmentVariables = {
        # 信頼の書き込みと claude の設定の読み先を、launchd の環境に頼らず固定する
        HOME = homeDir;
        # launchd の既定の PATH は /usr/bin:/bin だけのため、Conductor が呼ぶものを明示する
        PATH = builtins.concatStringsSep ":" [
          # m5 への ssh の ProxyCommand (RL-07)
          "${quartettoQtRelay}/bin"
          # G-11 の pnpm verify を Node.js 24 (LG-04) で動かす
          "${pkgs.nodejs_24}/bin"
          # claude-local の qt-gui-run (FIX-27)
          "${homeDir}/.local/bin"
          # gh (GitHub の MCP の代わり。R-37) は利用ユーザーのプロファイルにある
          "/etc/profiles/per-user/${username}/bin"
          "/run/current-system/sw/bin"
          "/nix/var/nix/profiles/default/bin"
          # git と pnpm は Homebrew にある
          "/opt/homebrew/bin"
          "/opt/homebrew/sbin"
          "/usr/local/bin"
          "/usr/bin"
          "/bin"
          "/usr/sbin"
          "/sbin"
        ];
        # mod と qt-relay の Hub の接続先。中継エージェントと同じ Hub を指す
        QT_HUB_URL = relay.hubUrl;
        # ローカルにはプロキシのトークン注入がないため、mod と qt-relay がこのファイルのトークンを付ける (FIX-32 (3))
        QT_HUB_TOKEN_FILE = tokenPath;
        # hostname (m1server) は executor の ssh_host (m1) と違うため、自ホストの判定に中継名を渡す (FIX-32 (5))
        QT_RELAY_HOST = relay.host;
      };
      # 起動の失敗と remote-control のセッション URL をここで追えるようにする
      StandardOutPath = logPath;
      StandardErrorPath = logPath;
    };
  };

  # 決まったパスの claude が新しい版に差し替わったら、新しい本体で起動し直させる
  launchd.user.agents.quartetto-conductor-claude-watch = {
    serviceConfig = {
      ProgramArguments = [
        "/bin/sh"
        "-c"
        # 入れ替えの途中で起こさないよう、差し替えが終わるまで待ってから起動し直す
        "/bin/sleep 20; /bin/launchctl kickstart -k gui/$(/usr/bin/id -u)/org.nixos.quartetto-conductor"
      ];
      # Homebrew の側を見ると、写しの読み取り (cp -c 等) でも反応して起動し直しが重なるため、写した先だけを見る
      WatchPaths = [ "${homeDir}/.local/libexec/claude-code/claude" ];
      RunAtLoad = false;
      LimitLoadToSessionType = "Aqua";
      StandardOutPath = logPath;
      StandardErrorPath = logPath;
    };
  };

  # ssh の ProxyCommand は zsh -c で動き /etc/zshenv が PATH を作り直すため、作り直し後も残る ~/.local/bin に qt-relay を置く (RL-07)
  system.activationScripts.postActivation.text = lib.mkAfter ''
    /bin/mkdir -p ${homeDir}/.local/bin
    /bin/ln -sf ${quartettoQtRelay}/bin/qt-relay ${homeDir}/.local/bin/qt-relay
  '';

  # ~/.ssh/config は sops の ssh_config で上書きされるため、RL-07 が書く中継の区画は別のファイルにし、ssh の全体設定から読ませる (FIX-37)
  environment.etc."ssh/ssh_config.d/060-quartetto-relay.conf".text = ''
    Include ${homeDir}/.ssh/quartetto/config
  '';
}
