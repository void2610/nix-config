# m1 の Conductor が止まったときの控えとして、w1 で Conductor を待機させる (手本は nix-darwin/modules/quartetto-conductor.nix)。
# Conductor が2つ動くと起こしや Console の返事を取り合うため、普段は止めておき、m1 に届かない間が続いたときだけ起動する
{
  config,
  lib,
  pkgs,
  quartettoQtRelay,
  ...
}:
let
  username = config.wsl.defaultUser;
  homeDir = config.users.users.${username}.home;
  # /mnt/c は改行と速さの問題があるため、Conductor の作業フォルダは WSL の側に置く
  repoDir = "${homeDir}/Documents/GitHub/quartetto";
  artifactsDir = "${homeDir}/Documents/claude-artifacts";
  # m1 と同じ Hub のトークンを使い、引き継いだ後も Hub からは同じ Conductor に見せる
  tokenPath = config.sops.secrets.quartetto_relay_token_m1.path;
  hubUrl = "https://quartetto-hub.void2610.workers.dev";
  relayHost = "w1";
  # Tailscale の名前。Mac の ssh 設定にある別名 m1 は w1 では引けない
  watchTarget = "m1server";
  # 1分おきの見張りで10回 (10分) 続けて届かなければ引き継ぐ
  missLimit = 10;
  stateDir = "${homeDir}/.local/state/quartetto";
  claude = "/etc/profiles/per-user/${username}/bin/claude";
  bridgePointer = "${homeDir}/.claude/projects/${
    builtins.replaceStrings [ "/" ] [ "-" ] repoDir
  }/bridge-pointer.json";
  resumeState = "${homeDir}/.local/share/quartetto/conductor-resume";
  # 新しいセッションへの切り替えの印。m1 と同じ場所に置き、知らせの道ができたらそのまま使えるようにする
  switchMarker = "${stateDir}/conductor-switched";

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

  # m1 と同じく、同期された古い版を止めて marketplace の最新版を動かす
  conductorSettings = pkgs.writeText "quartetto-conductor-settings.json" (
    builtins.toJSON {
      enabledPlugins = {
        "quartetto-conductor@synced" = false;
        "quartetto-conductor@quartetto" = true;
      };
      permissions.additionalDirectories = [ artifactsDir ];
    }
  );

  # Console の画像の縮小に Pillow が要る
  # qt-muse が Playwright で開くブラウザ。NixOS には Playwright が探す /opt/google/chrome が無いため場所を渡す
  museChrome = "${pkgs.google-chrome}/bin/google-chrome-stable";

  pythonWithPillow = pkgs.python3.withPackages (ps: [ ps.pillow ]);

  conductorPath = builtins.concatStringsSep ":" [
    # G-11 の pnpm verify を Node.js 24 (LG-04) で動かす
    # m5 への ssh の ProxyCommand (RL-07)
    "${quartettoQtRelay}/bin"
    # qt-muse (Muse への指示)
    "${homeDir}/.local/bin"
    "${pkgs.nodejs_24}/bin"
    "${pythonWithPillow}/bin"
    "${pkgs.pnpm}/bin"
    "${pkgs.git}/bin"
    "${pkgs.gh}/bin"
    "${pkgs.jq}/bin"
    "${pkgs.curl}/bin"
    "${pkgs.openssh}/bin"
    "${pkgs.procps}/bin"
    "${pkgs.coreutils}/bin"
    "${pkgs.gnugrep}/bin"
    # claude は Home Manager の版 (Mac と同じ版にそろえたもの) を使う
    "/etc/profiles/per-user/${username}/bin"
    "/run/current-system/sw/bin"
  ];

  # 起動の前に、作業フォルダの quartetto の clone を main の最新へ進める。
  # 引き継ぎが何日も後になると clone の CLAUDE.md と docs が古いまま Conductor が動くため、marketplace の mod と合わせて新しくする。
  # 人や Worker の作業を壊さないよう、main にいて変更 (追跡しているファイル) が無いときだけ fast-forward で進める。
  # 進められないときも Conductor の起動は止めない (古い docs でも、動かないよりよい)。理由は1行だけ journal に残す。
  # 起動の手順とは別の script にし、ExecStartPre で起こす。Conductor を起動せずにこれだけを走らせて確かめられるようにするため
  updateRepoScript = pkgs.writeShellScript "quartetto-conductor-update-repo" ''
    export PATH=${pkgs.git}/bin:${pkgs.coreutils}/bin
    repo=${repoDir}
    if [ ! -d "$repo/.git" ]; then
      echo "clone の更新を飛ばします: $repo に clone がありません"
      exit 0
    fi
    branch=$(git -C "$repo" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "(detached)")
    if [ "$branch" != main ]; then
      echo "clone の更新を飛ばします: main ではなく $branch にいます"
      exit 0
    fi
    # 追跡していないファイル (build 物など) は pull を妨げないので数えない
    if [ -n "$(git -C "$repo" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
      echo "clone の更新を飛ばします: 未コミットの変更があります"
      exit 0
    fi
    before=$(git -C "$repo" rev-parse --short HEAD)
    # GitHub に届かないときに起動を長く止めないよう、時間を区切る
    if err=$(timeout 120 git -C "$repo" pull --ff-only --quiet 2>&1); then
      after=$(git -C "$repo" rev-parse --short HEAD)
      if [ "$before" != "$after" ]; then echo "clone を main の最新へ進めました: $before -> $after"; fi
    else
      echo "clone の更新に失敗しました ($before のまま起動します): $(echo "$err" | tail -n 1)"
    fi
    exit 0
  '';

  # つなぎ直しが環境の復活に至らなかった回数を数え、2 回続いたら新しいセッションへ切り替える判定。標準出力はつなぎ直すセッション ID か new か空で、前の remote-control が動いている間は終了コード 3
  resumeCheck = pkgs.writeText "quartetto-conductor-resume-check.sh" ''
    # 確かめのため、記録の場所・時刻・ps を環境変数で差し替えられる
    pointer=''${QT_RC_POINTER:-${bridgePointer}}
    state=''${QT_RC_STATE:-${resumeState}}
    marker=''${QT_RC_MARKER:-${switchMarker}}
    now=''${QT_RC_NOW:-$(date +%s)}
    ps=''${QT_RC_PS:-ps}
    jq=${pkgs.jq}/bin/jq

    sid=$("$jq" -r '.sessionId // empty' "$pointer" 2>/dev/null)
    [ -n "$sid" ] || exit 0
    # 前の remote-control がまだフォルダを離していない間は、失敗にも試みにも数えない
    prev_pid=$("$jq" -r '.pid // empty' "$pointer" 2>/dev/null)
    if [ -n "$prev_pid" ] && "$ps" -p "$prev_pid" -o command= 2>/dev/null | grep -q "remote-control"; then
      exit 3
    fi
    # 復活の時刻はミリ秒の数値で、試みの開始時に控えた値から進んだかどうかで復活を見分ける
    revived=$("$jq" -r '.environmentRevivedAt // 0' "$pointer" 2>/dev/null)
    case $revived in "" | *[!0-9]*) revived=0 ;; esac
    last_sid="" fails=0 last_at=0 last_revived=0
    read -r last_sid fails last_at last_revived 2>/dev/null < "$state" || true
    case $fails in "" | *[!0-9]*) fails=0 ;; esac
    case $last_at in "" | *[!0-9]*) last_at=0 ;; esac
    case $last_revived in "" | *[!0-9]*) last_revived=0 ;; esac
    if [ "$last_sid" = "$sid" ] && [ "$last_at" -gt 0 ]; then
      if [ "$revived" -gt "$last_revived" ]; then
        fails=0
      else
        dur=$((now - last_at))
        # 復活待ちの途中で殺された試みは失敗に数えず、すぐ落ちたものと居座ったものだけ数える
        if [ "$dur" -ge 0 ] && { [ "$dur" -le 300 ] || [ "$dur" -ge 900 ]; }; then
          fails=$((fails + 1))
        fi
      fi
    else
      fails=0
    fi
    if [ "$fails" -ge 2 ]; then
      mv "$pointer" "$pointer.bak-$now"
      rm -f "$state"
      # 切り替えた知らせの道が w1 にはまだ無いため、印だけを残す
      mkdir -p "$(dirname "$marker")"
      echo "$now" > "$marker"
      echo new
      exit 0
    fi
    mkdir -p "$(dirname "$state")"
    echo "$sid $fails $now $revived" > "$state"
    echo "$sid"
  '';

  startScript = pkgs.writeShellScript "quartetto-conductor-start" ''
    export PATH=${conductorPath}
    dry=''${QT_CONDUCTOR_DRY_RUN:-}
    log() { echo "$(date '+%Y-%m-%dT%H:%M:%S%z') $*"; }

    # 起動直後は sops-nix がまだトークンを置いていないことがあるため、最大 10 分待つ
    i=0
    while [ ! -s ${tokenPath} ] && [ "$i" -lt 600 ] && [ -z "$dry" ]; do
      sleep 1
      i=$((i+1))
    done
    if [ ! -r ${tokenPath} ] || [ ! -s ${tokenPath} ]; then
      log "Hub のトークン (${tokenPath}) を読めません"
      exit 1
    fi
    [ -n "$dry" ] && log "空走り: トークンのファイルを読めます"

    if [ ! -d ${repoDir}/.git ]; then
      log "${repoDir} に quartetto のクローンがありません"
      [ -z "$dry" ] && sleep 300
      exit 1
    fi

    # ~/.claude.json は Worker の claude も書き換えるため、信頼済みなら触らず、書くときは一時ファイルから置き換える
    claude_json=${homeDir}/.claude.json
    if ! jq -e --arg p ${repoDir} '.projects[$p].hasTrustDialogAccepted == true' "$claude_json" >/dev/null 2>&1; then
      if [ -n "$dry" ]; then
        log "空走り: ${repoDir} はまだ信頼されていません (本番では書き込みます)"
      else
        [ -f "$claude_json" ] || echo '{}' > "$claude_json"
        tmp="$claude_json.quartetto-conductor.$$"
        if jq --arg p ${repoDir} --argjson d '${trustDefaults}' \
          '.projects[$p] = ((.projects[$p] // $d) + {hasTrustDialogAccepted: true})' \
          "$claude_json" > "$tmp"; then
          chmod 600 "$tmp"
          mv "$tmp" "$claude_json"
          log "${repoDir} を信頼済みにしました"
        else
          rm -f "$tmp"
          log "~/.claude.json を読めず、信頼を書けませんでした"
          exit 1
        fi
      fi
    fi

    plugin=quartetto-conductor@quartetto
    installed() {
      ${claude} plugin list --json 2>/dev/null |
        jq -e --arg id "$plugin" '[.. | objects | select(.id? == $id and .scope? == "user")] | length > 0' >/dev/null
    }
    installed_sha() {
      jq -r --arg id "$plugin" '.plugins[$id][]? | select(.scope == "user") | .gitCommitSha // empty' \
        ${homeDir}/.claude/plugins/installed_plugins.json 2>/dev/null
    }
    marketplace_sha() {
      git -C ${homeDir}/.claude/plugins/marketplaces/quartetto rev-parse HEAD 2>/dev/null
    }
    if [ -n "$dry" ]; then
      if installed; then log "空走り: $plugin は入っています"; else log "空走り: $plugin はまだ入っていません (本番では marketplace から入れます)"; fi
    else
      # marketplace の取得は GitHub への接続が要るため、失敗したら間を置いてやり直す
      refreshed=0
      for attempt in 1 2 3 4 5; do
        if ${claude} plugin marketplace list 2>/dev/null | grep -q "quartetto"; then
          ${claude} plugin marketplace update quartetto >/dev/null 2>&1 && refreshed=1
        else
          ${claude} plugin marketplace add void2610/quartetto >/dev/null 2>&1 && refreshed=1
        fi
        [ "$refreshed" = 1 ] && break
        sleep 30
      done
      if [ "$refreshed" = 1 ] && installed && [ -n "$(marketplace_sha)" ] && [ "$(installed_sha)" = "$(marketplace_sha)" ]; then
        :
      elif [ "$refreshed" = 1 ]; then
        # plugin.json の version が変わらないため plugin update は新しいコミットを取らない。入れ直して最新にする
        if installed; then ${claude} plugin uninstall "$plugin" --scope user >/dev/null 2>&1; fi
        ${claude} plugin install "$plugin" --scope user >/dev/null 2>&1 || log "$plugin を入れられませんでした"
      else
        log "marketplace quartetto を取得できず、入っている $plugin のまま起動します"
      fi
      # ガードの無い Conductor を bypassPermissions で動かさないよう、最新版が無ければ起動しない
      if ! installed; then
        log "$plugin が入っていないため、Conductor を起動しません"
        exit 1
      fi
    fi

    # 起動し直しで会話と文脈を失わないよう、前回のセッションにつなぎ直す。空走りでは判定を進めない
    sid=""
    if [ -n "$dry" ]; then
      sid=$(jq -r '.sessionId // empty' ${bridgePointer} 2>/dev/null)
    else
      resume=$(/bin/bash ${resumeCheck})
      resume_rc=$?
      # 止めた前の remote-control がフォルダを離すまで数分かかることがあり、その間は判定を進めずに待つ
      if [ "$resume_rc" = 3 ]; then
        log "前の Conductor がまだ動いているため、止まるのを待ちます"
        sleep 30
        exit 1
      fi
      case $resume in
        new) log "つなぎ直しが 2 回続けて環境の復活に至らなかったため、記録を退避して新しいセッションを作ります" ;;
        "") ;;
        *) sid=$resume ;;
      esac
    fi

    cd ${repoDir} || exit 1
    if [ -n "$sid" ]; then
      set -- ${claude} remote-control --permission-mode bypassPermissions --session-id "$sid" --name Conductor --settings ${conductorSettings}
      log "前回のセッションにつなぎ直します"
    else
      # --spawn session が無いと人間のアプリにフォルダが出ず、セッションを始められない
      set -- ${claude} remote-control --permission-mode bypassPermissions --spawn session --name Conductor --settings ${conductorSettings}
      log "Conductor を新しいセッションで起動します"
    fi
    if [ -n "$dry" ]; then
      log "空走り: QT_HUB_URL=$QT_HUB_URL QT_HUB_TOKEN_FILE=$QT_HUB_TOKEN_FILE QT_RELAY_HOST=$QT_RELAY_HOST HOME=$HOME"
      log "空走り: node $(node -v) / $(python3 -c 'import PIL; print("Pillow", PIL.__version__)') / pnpm $(pnpm -v) / $(gh --version | head -1) / $(git --version) / claude $(${claude} --version)"
      log "空走り: cwd=$(pwd)"
      # セッション ID をログに残さないよう、長い英数字は伏せて出す
      log "空走り: exec $(printf '%s' "$*" | ${pkgs.gnused}/bin/sed -E 's/[A-Za-z0-9_-]{16,}/<伏せた>/g')"
      exit 0
    fi
    exec "$@"
  '';

  # m1 の 22 番に TCP で届くかだけを見る (w1 の鍵は m1 に入っていないため ssh の認証には頼らない)
  takeoverScript = pkgs.writeShellScript "quartetto-conductor-takeover" ''
    export PATH=${pkgs.netcat-openbsd}/bin:${pkgs.coreutils}/bin:${pkgs.systemd}/bin
    target=''${QT_TAKEOVER_TARGET:-${watchTarget}}
    state=''${QT_TAKEOVER_STATE_DIR:-${stateDir}}
    dry=''${QT_TAKEOVER_DRY_RUN:-}
    mkdir -p "$state"
    misses_file="$state/takeover-misses"
    # 引き継いだ印。m1 が戻っても w1 を勝手に止めると Conductor が消えるため、印がある間は動かし続け、戻しは人と Conductor が決める
    marker="$state/took-over"
    start() {
      if [ -n "$dry" ]; then
        echo "空走り: systemctl --user start quartetto-conductor.service"
      else
        systemctl --user start quartetto-conductor.service
      fi
    }
    if [ -e "$marker" ]; then
      echo "引き継ぎ済み ($marker) のため Conductor を動かしたままにします"
      start
      exit 0
    fi
    if nc -z -w 5 "$target" 22 >/dev/null 2>&1; then
      [ -s "$misses_file" ] && echo "$target に届きました。数え直します"
      rm -f "$misses_file"
      exit 0
    fi
    misses=$(( $(cat "$misses_file" 2>/dev/null || echo 0) + 1 ))
    echo "$misses" > "$misses_file"
    echo "$target の 22 番に届きません ($misses/${toString missLimit})"
    if [ "$misses" -ge ${toString missLimit} ]; then
      date '+%Y-%m-%dT%H:%M:%S%z' > "$marker"
      rm -f "$misses_file"
      echo "$target に ${toString missLimit} 回続けて届かなかったため、w1 で Conductor を起動します"
      start
    fi
  '';
in
{
  sops.secrets.quartetto_relay_token_m1 = {
    owner = username;
    group = "users";
    mode = "0400";
  };

  # 引き継いだ後も Hub と Console のデプロイとスモークを w1 で行えるよう、m1 と同じ鍵を置く
  sops.secrets.cloudflare_api_token = {
    owner = username;
    # Workers と D1 を書き換えられる鍵なので、他ユーザーから読めないようにする
    mode = "0600";
  };

  systemd.user.services.quartetto-conductor = {
    description = "Quartetto Conductor (m1 の控え)";
    # 既定では起動しない。見張りの timer が引き継ぐときだけ start する
    unitConfig = {
      ConditionUser = username;
      # 落ち続けても systemd が諦めず、Restart で起こし続ける
      StartLimitIntervalSec = 0;
    };
    serviceConfig = {
      # 起動の前に clone を進める (上の updateRepoScript を参照)。先頭の - で、万一失敗しても起動を止めない
      ExecStartPre = "-${updateRepoScript}";
      ExecStart = "${startScript}";
      Restart = "always";
      RestartSec = 30;
    };
    environment = {
      HOME = homeDir;
      # systemd の既定の PATH を置き換え、Conductor が呼ぶものを明示する
      PATH = lib.mkForce conductorPath;
      QT_HUB_URL = hubUrl;
      QT_HUB_TOKEN_FILE = tokenPath;
      # 自ホストの判定に使う中継名。Hub の executor w1 と合わせる
      QT_RELAY_HOST = relayHost;
      QT_MUSE_CHROME = museChrome;
    };
  };

  systemd.user.services.quartetto-conductor-takeover = {
    description = "m1 に届かない間が続いたら Conductor を w1 で引き継ぐ";
    unitConfig.ConditionUser = username;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${takeoverScript}";
    };
  };

  systemd.user.timers.quartetto-conductor-takeover = {
    wantedBy = [ "timers.target" ];
    unitConfig.ConditionUser = username;
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "1min";
      AccuracySec = "10s";
    };
  };

  systemd.tmpfiles.rules = [
    "d ${artifactsDir} 0755 ${username} users -"
    "d ${stateDir} 0755 ${username} users -"
  ];

  # m1 と同じく、RL-07 が書く中継の区画を ssh から読ませる (NixOS の ssh は ssh_config.d を読まない)
  home-manager.users.${username} =
    { config, ... }:
    {
      programs.ssh.includes = [ "${homeDir}/.ssh/quartetto/config" ];
      # qt-muse は clone の build 物を直接指し、pull と build だけで新しい版に替わるようにする
      home.file.".local/bin/qt-muse".source =
        config.lib.file.mkOutOfStoreSymlink "${repoDir}/tools/qt-muse/dist/cli.js";
    };
}
