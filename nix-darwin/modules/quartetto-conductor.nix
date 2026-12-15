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
  # 見張りが前回までの止まりの回数・起動し直した時刻・出した知らせを持つ場所
  watchState = "${homeDir}/.local/state/quartetto/conductor-watch";
  # 新しいセッションへの切り替えを見張りが知らせるため、起動側が印を残す場所
  switchMarker = "${homeDir}/.local/state/quartetto/conductor-switched";
  # Conductor がターンの途中で自分を止めないよう、起動し直しの予約を置く場所
  restartRequest = "${homeDir}/.local/state/quartetto/conductor-restart-request.json";
  # 予約の後にターンが終わったかを見張りが確かめるため、ターンの状態を置く場所
  turnState = "${homeDir}/.local/state/quartetto/conductor-turn.json";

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

  # つなぎ直しが環境の復活に至らなかった回数を数え、2 回続いたら新しいセッションへ切り替える判定。標準出力はつなぎ直すセッション ID か new か空で、前の remote-control が動いている間は終了コード 3
  resumeCheck = pkgs.writeText "quartetto-conductor-resume-check.sh" ''
    # 確かめのため、記録の場所・時刻・ps を環境変数で差し替えられる
    pointer=''${QT_RC_POINTER:-${bridgePointer}}
    state=''${QT_RC_STATE:-${resumeState}}
    marker=''${QT_RC_MARKER:-${switchMarker}}
    now=''${QT_RC_NOW:-$(/bin/date +%s)}
    ps=''${QT_RC_PS:-/bin/ps}
    jq=${pkgs.jq}/bin/jq

    sid=$("$jq" -r '.sessionId // empty' "$pointer" 2>/dev/null)
    [ -n "$sid" ] || exit 0
    # 前の remote-control がまだフォルダを離していない間は、失敗にも試みにも数えない
    prev_pid=$("$jq" -r '.pid // empty' "$pointer" 2>/dev/null)
    if [ -n "$prev_pid" ] && "$ps" -p "$prev_pid" -o command= 2>/dev/null | /usr/bin/grep -q "remote-control"; then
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
      /bin/mv "$pointer" "$pointer.bak-$now"
      /bin/rm -f "$state"
      # 切り替えた知らせは見張りが出すため、印だけを残す
      /bin/mkdir -p "$(/usr/bin/dirname "$marker")"
      echo "$now" > "$marker"
      echo new
      exit 0
    fi
    /bin/mkdir -p "$(/usr/bin/dirname "$state")"
    echo "$sid $fails $now $revived" > "$state"
    echo "$sid"
  '';

  # Conductor が動いているかを 1 分おきに外から確かめ、止まっていれば原因を Console に知らせ、直せるものは起動し直して直す。
  # TCC の確認は起動し直しても消えず確認が増えるだけなので、知らせるだけで Conductor には触らない
  watchScript = pkgs.writeText "quartetto-conductor-watch.sh" ''
    # 確かめのため、時刻・しきい値・Hub・launchctl・ps・TCC のログの出どころを環境変数で差し替えられる
    now=''${QT_CW_NOW:-$(/bin/date +%s)}
    state_file=''${QT_CW_STATE:-${watchState}}
    hub=''${QT_CW_HUB_URL:-''${QT_HUB_URL:-}}
    token_file=''${QT_CW_TOKEN_FILE:-''${QT_HUB_TOKEN_FILE:-}}
    host=''${QT_CW_HOST:-${relay.host}}
    launchctl=''${QT_CW_LAUNCHCTL:-/bin/launchctl}
    ps=''${QT_CW_PS:-/bin/ps}
    curl=''${QT_CW_CURL:-${pkgs.curl}/bin/curl}
    bridge_pointer=''${QT_CW_BRIDGE_POINTER:-${bridgePointer}}
    switch_marker=''${QT_CW_SWITCH_MARKER:-${switchMarker}}
    restart_request=''${QT_CW_RESTART_REQUEST:-${restartRequest}}
    turn_state=''${QT_CW_TURN_STATE:-${turnState}}
    takeover=''${QT_CW_TAKEOVER:-/bin/bash ${takeoverCheck}}
    # 1・2 回だけの止まりは一時的なもの (ターンの切れ目・Hub の揺れ) として動かない
    strikes_needed=''${QT_CW_STRIKES:-3}
    grace=''${QT_CW_GRACE:-300}
    # Console が「止まっている」を出すのと同じしきい値 (CN-15)
    stale=''${QT_CW_STALE:-300}
    reply_wait=''${QT_CW_REPLY_WAIT:-600}
    pending_wait=''${QT_CW_PENDING_WAIT:-300}
    kick_interval=''${QT_CW_KICK_INTERVAL:-1800}
    kick_wait=''${QT_CW_KICK_WAIT:-600}
    # 復活に 12 分以上かかった回があるため、復活待ちの起動し直しは 20 分待つ
    revival_wait=''${QT_CW_REVIVAL_WAIT:-1200}
    ok_log_interval=''${QT_CW_OK_LOG_INTERVAL:-3600}
    # 予約が古すぎると前提が変わっているため、期限を過ぎたら起動し直さずに知らせる
    restart_max_age=''${QT_CW_RESTART_MAX_AGE:-86400}
    case $restart_max_age in "" | *[!0-9]*) restart_max_age=86400 ;; esac
    uid=$(/usr/bin/id -u)
    service=gui/$uid/org.nixos.quartetto-conductor
    agents_dir=''${QT_CW_AGENTS_DIR:-${homeDir}/Library/LaunchAgents}

    log() { echo "$(/bin/date -r "$now" '+%Y-%m-%dT%H:%M:%S%z') [watch] $*"; }
    hhmm() { /bin/date -r "$1" '+%H:%M'; }

    # 前回までの様子。自分で書いた key=value だけを読む
    status="" strikes=0 since=0 boot_at=0 last_pid="" last_kick=0 episode_kicked=0 notified="" last_ok_log=0 was_applying="" takeover_at=0 diag_pid=""
    restart_seen_at=0 restart_seen_pid="" restart_retry_at=0 restart_fail_notified=0
    # shellcheck disable=SC1090
    [ -f "$state_file" ] && . "$state_file"
    # 状態ファイルが壊れていても予約の判定で落ちないよう、数値でない値は初期値に戻す
    case $restart_seen_at in "" | *[!0-9]*) restart_seen_at=0 ;; esac
    case $restart_seen_pid in *[!0-9]*) restart_seen_pid="" ;; esac
    case $restart_retry_at in "" | *[!0-9]*) restart_retry_at=0 ;; esac
    case $restart_fail_notified in "" | *[!0-9]*) restart_fail_notified=0 ;; esac
    save() {
      /bin/mkdir -p "$(/usr/bin/dirname "$state_file")"
      cat > "$state_file.tmp" <<STATE
    status=$status
    strikes=$strikes
    since=$since
    boot_at=$boot_at
    last_pid=$cur_pid
    last_kick=$last_kick
    episode_kicked=$episode_kicked
    notified="$notified"
    last_ok_log=$last_ok_log
    was_applying=$applying
    takeover_at=$takeover_at
    diag_pid=$diag_pid
    restart_seen_at=$restart_seen_at
    restart_seen_pid=$restart_seen_pid
    restart_retry_at=$restart_retry_at
    restart_fail_notified=$restart_fail_notified
    STATE
      /bin/mv "$state_file.tmp" "$state_file"
    }

    # Hub に届かなくても、ログには必ず残す。トークンは引数に出さず curl の設定として標準入力から渡す
    hub_curl() {
      [ -n "$hub" ] && [ -s "$token_file" ] || return 1
      token=$(/usr/bin/tr -d '[:space:]' < "$token_file")
      # 届かない間のエラーを毎分ログに書かないよう、curl のエラー出力は捨てて呼び出し側で記録する
      printf 'header = "Authorization: Bearer %s"\n' "$token" |
        "$curl" -s -f -m 15 -K - "$@"
    }
    # 届いたかどうかを返すため、知らせを消してよいかの判定に使える
    notify() {
      log "知らせ: $1"
      # 本体の pid を持つ body を上書きしないよう、知らせの本文は別の変数に入れる
      payload=$(${pkgs.jq}/bin/jq -cn --arg t "$1" '{text: $t, finalized: true}')
      if hub_curl -o /dev/null -H 'Content-Type: application/json' --data-binary "$payload" "$hub/v1/console/replies"; then
        return 0
      fi
      log "Hub に届かず、ログにだけ残しました"
      return 1
    }

    # Conductor が自分で bootout すると launchd から消え、kickstart では戻らないため plist から読み込み直す
    ensure_loaded() {
      "$launchctl" print "gui/$uid/$1" >/dev/null 2>&1 && return 0
      log "見張り: $1 が launchd に読み込まれていないため読み込み直します"
      if "$launchctl" bootstrap "gui/$uid" "$agents_dir/$1.plist"; then
        notify "$1 が launchd から外れていたので読み込み直しました"
      else
        notify "$1 が launchd から外れていて、読み込み直しにも失敗しました。ログ: ${logPath}"
      fi
    }

    pid_of() { "$launchctl" print "$1" 2>/dev/null | /usr/bin/awk '$1 == "pid" && $2 == "=" { print $3; exit }'; }

    # 予約を消したら、控えた pid と再試行の時刻を次の予約に持ち越さない
    clear_restart_request() {
      /bin/rm -f "$restart_request"
      restart_seen_at=0 restart_seen_pid="" restart_retry_at=0 restart_fail_notified=0
    }

    # 会話を動かす本体は remote-control の子として --sdk-url 付きで立つ
    body_pid() {
      "$ps" -axo pid=,ppid=,command= | /usr/bin/awk -v p="$1" '$2 == p && /--sdk-url/ { print $1; exit }'
    }

    # ps の etime ([[dd-]hh:]mm:ss) を秒にする
    pid_age() {
      "$ps" -p "$1" -o etime= 2>/dev/null | /usr/bin/awk '{
        d = 0; t = $1
        if (index(t, "-")) { split(t, a, "-"); d = a[1]; t = a[2] }
        n = split(t, b, ":"); s = 0
        for (i = 1; i <= n; i++) s = s * 60 + b[i]
        print d * 86400 + s }'
    }

    tcc_lines() {
      if [ -n "''${QT_CW_TCC_FIXTURE:-}" ]; then
        /bin/cat "$QT_CW_TCC_FIXTURE"
      else
        /usr/bin/log show --start "$(/bin/date -r "$1" '+%Y-%m-%d %H:%M:%S')" --style compact \
          --predicate 'subsystem == "com.apple.TCC" AND (eventMessage CONTAINS "AUTHREQ_PROMPTING" OR eventMessage CONTAINS "AUTHREQ_RESULT")' 2>/dev/null
      fi
    }

    # 同じ msgID の AUTHREQ_RESULT がまだ無い、Conductor の pid への確認の service を出す。確認は答えるまで RESULT が出ない
    tcc_pending() {
      tcc_lines "$2" | /usr/bin/awk -v pids="$1" '
        BEGIN { n = split(pids, a, " "); for (i = 1; i <= n; i++) want["pid=" a[i] ","] = 1 }
        match($0, /msgID=[^,]*,/) { id = substr($0, RSTART, RLENGTH) }
        /AUTHREQ_PROMPTING/ && match($0, /pid=[0-9]+,/) && (substr($0, RSTART, RLENGTH) in want) && match($0, /service=[^,]*/) { pending[id] = substr($0, RSTART + 8, RLENGTH - 8) }
        /AUTHREQ_RESULT/ { delete pending[id] }
        END { for (k in pending) print pending[k] }' | /usr/bin/head -n 1
    }

    service_label() {
      case $1 in
        kTCCServiceSystemPolicyDocumentsFolder) echo "書類フォルダ" ;;
        kTCCServiceSystemPolicyDesktopFolder) echo "デスクトップフォルダ" ;;
        kTCCServiceSystemPolicyDownloadsFolder) echo "ダウンロードフォルダ" ;;
        *) echo "$1" ;;
      esac
    }

    # Hub の時刻 (小数秒つきの ISO 8601) を秒にする
    jq_epoch='def ep: if . == null then 0 else (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601) end;'

    cur_pid=$(pid_of "$service")
    body=""
    [ -n "$cur_pid" ] && body=$(body_pid "$cur_pid")
    # 起動し直しの判断に使うため、remote-control 自体が居るかとその起動からの時間を先に取る
    rc="" rc_age=""
    if [ -n "$cur_pid" ]; then
      "$ps" -p "$cur_pid" -o command= 2>/dev/null | /usr/bin/grep -q "remote-control" && rc=1
      rc_age=$(pid_age "$cur_pid")
      case $rc_age in "" | *[!0-9]*) rc_age="" ;; esac
    fi
    revival=""
    [ -n "$rc" ] && [ -z "$body" ] && revival=1

    # 新しいセッションへの切り替えは起動側が印を残すため、知らせはここで 1 回だけ出す
    if [ -f "$switch_marker" ]; then
      switched_at=$(/bin/cat "$switch_marker" 2>/dev/null)
      case $switched_at in "" | *[!0-9]*) switched_at=$now ;; esac
      if notify "Conductor が新しいセッションに切り替えました ($(hhmm "$switched_at")、理由: つなぎ直しが 2 回続けて環境の復活に至らなかったため)"; then
        /bin/rm -f "$switch_marker"
      fi
    fi

    # 当てている間は Conductor が下ろされ起動し直されるため、当て終わりを起動とみなして待つ
    applying=""
    [ -n "$(pid_of "gui/$uid/com.void2610.qt-apply-nix")" ] && applying=1
    if [ -n "$applying" ] && [ -z "$was_applying" ]; then log "見張り: nix-config を当てている間は動きません"; fi
    # 当てている間は nix-darwin が下ろして読み込み直すため、外れていても触らない
    [ -z "$applying" ] && ensure_loaded org.nixos.quartetto-conductor-claude-watch
    # 正常だった Conductor の pid が変わったら起動とみなす。止まったまま落ち続ける間は起動に数えず、知らせを遅らせない
    if [ -n "$applying" ] || [ "$boot_at" = 0 ] || { [ -n "$cur_pid" ] && [ "$cur_pid" != "$last_pid" ] && [ "$status" = ok ]; }; then
      boot_at=$now
    fi

    # 知らせの「HH:MM から止まっていた」には、見えたことのうち最も早い時刻を使う
    reasons="" evidence_at=$now
    add_reason() {
      reasons="''${reasons:+''${reasons}、}$1"
      [ -n "''${2:-}" ] && [ "$2" -lt "$evidence_at" ] && evidence_at=$2
      :
    }
    # 打つ手が違うため、remote-control が居ない止まりと復活待ちを分けて知らせる
    if [ -n "$revival" ]; then
      add_reason "復活待ち (remote-control は居るが Connecting に達していない)"
    elif [ -z "$body" ]; then
      add_reason "remote-control が居ない"
    fi

    hub_ok="" limit_until=0
    if conv=$(hub_curl "$hub/v1/console/conversation") && pend=$(hub_curl "$hub/v1/console/messages?pending=1"); then
      hub_ok=1
      read -r hb limit_until last_msg <<EOF2
    $(printf '%s' "$conv" | ${pkgs.jq}/bin/jq -r "$jq_epoch"' [
        (.conductor.heartbeat_at | ep),
        (.conductor.usage_limit_until | ep),
        (if (.items | length) > 0 and .items[-1].kind == "message" then (.items[-1].created_at | ep) else 0 end)
      ] | @tsv')
    EOF2
      read -r pend_n pend_oldest <<EOF2
    $(printf '%s' "$pend" | ${pkgs.jq}/bin/jq -r "$jq_epoch"' [(.items | length), ([.items[].created_at | ep] | min // 0)] | @tsv')
    EOF2
      [ "''${hb:-0}" -gt 0 ] && [ $((now - hb)) -gt "$stale" ] && add_reason "heartbeat が $(hhmm "$hb") から更新されていない" "$hb"
      [ "''${last_msg:-0}" -gt 0 ] && [ $((now - last_msg)) -gt "$reply_wait" ] && add_reason "$(hhmm "$last_msg") の人間の発言に返事が無い" "$last_msg"
      [ "''${pend_n:-0}" -gt 0 ] && [ $((now - pend_oldest)) -gt "$pending_wait" ] && add_reason "伝言 $pend_n 件が $(hhmm "$pend_oldest") から Conductor に渡っていない" "$pend_oldest"
    fi

    # 様子を1つに決める。本体が居ない判定は Hub に届かなくても使う
    tcc_service=""
    if [ -z "$reasons" ]; then
      if [ -n "$hub_ok" ]; then kind=ok; else kind=hub_down; fi
    elif [ "''${limit_until:-0}" -gt "$now" ]; then
      kind=limit
    else
      if [ -n "$cur_pid" ]; then
        tcc_service=$(tcc_pending "$cur_pid $body" $((now - ''${rc_age:-3600})))
      fi
      if [ -n "$tcc_service" ]; then kind=tcc; else kind=stuck; fi
    fi
    # Hub に届かないとき、Hub の値に頼る判定では動かない
    if [ -z "$hub_ok" ] && [ "$kind" != ok ] && [ -n "$body" ]; then kind=hub_down; fi

    # 引き継ぎの間の止まりは、引き継ぎに入ったときの 1 回だけ記録する
    if [ "$kind" != "$status" ] && ! { [ "$status" = takeover ] && [ "$kind" = stuck ]; }; then
      case $kind in
        ok) log "見張り: 正常" ;;
        hub_down) log "見張り: Hub ($hub) に届かないため、Hub の値では判定しません" ;;
        limit) log "見張り: 使用量の上限で止まっています ($(hhmm "$limit_until") まで)。何もしません" ;;
        *) log "見張り: 止まりの疑い ($reasons)" ;;
      esac
      [ "$kind" = ok ] && last_ok_log=$now
    elif [ "$kind" = ok ] && [ $((now - last_ok_log)) -ge "$ok_log_interval" ]; then
      log "見張り: 正常"
      last_ok_log=$now
    fi

    case $kind in
      stuck | tcc)
        [ "$strikes" = 0 ] && since=$evidence_at
        strikes=$((strikes + 1)) ;;
      *) strikes=0 since=0 ;;
    esac

    if [ "$kind" = ok ] && [ -n "$notified" ]; then
      notify "Conductor が戻りました"
      notified="" episode_kicked=0
    fi

    # w1 への ssh を毎分打たないよう、引き継ぎの印は 5 分おきにだけ確かめ直す
    in_takeover() {
      [ "$status" = takeover ] && [ $((now - takeover_at)) -lt 300 ] && return 0
      $takeover </dev/null && takeover_at=$now
    }

    # 理由がどこにも残らないまま居座る形を追えるよう、復活待ちが長引いたら状態を 1 回だけログに残す
    if [ -n "$revival" ] && [ -n "$rc_age" ] && [ "$rc_age" -ge "$revival_wait" ] && [ "$diag_pid" != "$cur_pid" ]; then
      diag_pid=$cur_pid
      log "見張り: 復活待ちが $((rc_age / 60)) 分続いています。プロセス: $("$ps" -p "$cur_pid" -o pid=,ppid=,etime=,state=,command= 2>/dev/null | /usr/bin/sed -E 's/[A-Za-z0-9_-]{16,}/<伏せた>/g')"
      if [ -f "$bridge_pointer" ]; then
        log "見張り: bridge-pointer.json: $(${pkgs.jq}/bin/jq -c 'walk(if type == "string" and length >= 16 then "<伏せた>" else . end)' "$bridge_pointer" 2>/dev/null || echo 読めませんでした)"
      else
        log "見張り: bridge-pointer.json がありません"
      fi
    fi

    # 予約の後にターンが終わったときだけ起動し直し、ターンの途中では止めない
    restart_attempted=""
    if [ -f "$restart_request" ]; then
      if restart_parsed=$(${pkgs.jq}/bin/jq -er 'if type == "object" and (.requested_at | type == "number") and .requested_at >= 0 and .requested_at < 100000000000000 and .requested_at == (.requested_at | floor) and ((.reason // "") | type == "string") then "\(.requested_at | floor)\n\((.reason // "") | gsub("[[:cntrl:]]+"; " ") | .[0:200])" else error end' "$restart_request" 2>/dev/null); then
        restart_requested_at=$(printf '%s\n' "$restart_parsed" | /usr/bin/head -n 1)
        restart_reason=$(printf '%s\n' "$restart_parsed" | /usr/bin/sed -n '2p')
        if [ -n "$restart_reason" ]; then
          restart_detail="理由: ''${restart_reason}、予約: $(hhmm $((restart_requested_at / 1000)))"
        else
          restart_detail="予約: $(hhmm $((restart_requested_at / 1000)))"
        fi
        if [ "$restart_requested_at" = 0 ]; then
          log "見張り: 起動し直しの予約が取り消されたため、印を消します"
          clear_restart_request
        else
          # 上書きされた予約では、控えた pid と再試行の時刻を取り直す
          if [ "$restart_seen_at" != "$restart_requested_at" ]; then
            restart_seen_at=$restart_requested_at restart_seen_pid=$cur_pid restart_retry_at=0 restart_fail_notified=0
            log "見張り: 起動し直しの予約を受け付けました ($restart_detail)"
          elif [ -z "$restart_seen_pid" ] && [ -n "$cur_pid" ]; then
            restart_seen_pid=$cur_pid
          fi
          if [ -n "$restart_seen_pid" ] && [ -n "$cur_pid" ] && [ "$cur_pid" != "$restart_seen_pid" ]; then
            log "見張り: 予約の後に本体の pid が $restart_seen_pid から $cur_pid に変わったため、別の経路で起動し直されたものとして予約を消します ($restart_detail)"
            clear_restart_request
          elif [ $((now * 1000 - restart_requested_at)) -gt $((restart_max_age * 1000)) ]; then
            notify "Conductor の起動し直しの予約が期限切れになったため、起動し直さずに予約を消しました ($restart_detail)"
            clear_restart_request
          elif [ ! -f "$turn_state" ]; then
            log "見張り: ターンの印 ($turn_state) が無いため、この回は起動し直しません"
          elif turn_parsed=$(${pkgs.jq}/bin/jq -er 'if type == "object" and (.state == "running" or .state == "ended") and ((.turn_id == null) or (.turn_id | type == "string" or type == "number")) and ((.ended_at // 0) | type == "number") and ((.ended_at // 0) >= 0) and ((.ended_at // 0) < 100000000000000) and (.state == "running" or (.ended_at | type == "number")) then [.state, (if .turn_id == null or .turn_id == "" then "0" else "1" end), ((.ended_at // 0) | floor)] | @tsv else error end' "$turn_state" 2>/dev/null); then
            read -r turn_state_value turn_has_id turn_ended_at <<EOF2
    $turn_parsed
    EOF2
            # 当て中・復活待ち・TCC の確認中は起動し直しても直らないため、予約のまま待つ
            if [ "$turn_state_value" = ended ] && [ "$turn_has_id" = 1 ] && [ "$turn_ended_at" -gt "$restart_requested_at" ] && [ -z "$applying" ] && [ -n "$body" ] && [ "$kind" != tcc ] && [ "$now" -ge "$restart_retry_at" ]; then
              if in_takeover; then
                [ "$status" = takeover ] || log "見張り: w1 に引き継ぎの印があるため、予約では起動し直しません"
                kind=takeover
              else
                restart_attempted=1
                ensure_loaded org.nixos.quartetto-conductor
                log "見張り: 予約の後にターンが終わったため、$service を起動し直します ($restart_detail)"
                if "$launchctl" kickstart -k "$service"; then
                  clear_restart_request
                  last_kick=$now boot_at=$now strikes=0
                  notify "Conductor を予約どおり起動し直しました ($restart_detail)"
                else
                  log "見張り: 予約による起動し直しに失敗しました ($restart_detail)"
                  restart_retry_at=$((now + kick_wait))
                  if [ "$restart_fail_notified" = 0 ]; then
                    notify "Conductor の起動し直しの予約を実行しようとしましたが、起動し直しに失敗しました ($restart_detail)。予約は残しています"
                    restart_fail_notified=1
                  fi
                fi
              fi
            fi
          else
            log "見張り: ターンの印 ($turn_state) が読めないか形が違うため、この回は起動し直しません"
          fi
        fi
      else
        log "見張り: 起動し直しの予約の印 ($restart_request) が読めないか形が違うため、この回は起動し直しません"
      fi
    elif [ "$restart_seen_at" != 0 ]; then
      # 印が外で消えたら、控えた pid と再試行の時刻を次の予約に持ち越さない
      restart_seen_at=0 restart_seen_pid="" restart_retry_at=0 restart_fail_notified=0
    fi

    # 復活待ちを途中で切らないよう、起動し直しから一定時間は起動し直さない
    revival_hold=""
    next_kick_at=$((last_kick + kick_interval))
    if [ -n "$revival" ] && [ -n "$rc_age" ]; then
      revival_until=$((now - rc_age + revival_wait))
      [ "$revival_until" -gt "$next_kick_at" ] && next_kick_at=$revival_until
      [ "$now" -lt "$revival_until" ] && revival_hold=1
    fi

    act=""
    # 予約で起動し直した回に止まりの判定でも重ねて起動し直さない
    if [ -z "$restart_attempted" ] && [ "$strikes" -ge "$strikes_needed" ]; then
      if [ -n "$applying" ]; then
        :
      elif [ $((now - boot_at)) -lt "$grace" ]; then
        :
      else
        act=1
      fi
    fi

    if [ -n "$act" ] && [ "$kind" = tcc ]; then
      case " $notified " in *" tcc "*) ;; *)
        notify "$host の画面に claude の$(service_label "$tcc_service")の許可の確認が出ていて Conductor が止まっています。画面で「許可」を押してください"
        notified="$notified tcc" ;;
      esac
    elif [ -n "$act" ] && [ "$kind" = stuck ]; then
      if [ "$episode_kicked" = 1 ] && [ $((now - last_kick)) -lt "$kick_wait" ]; then
        :
      else
        if [ -n "$revival" ] && { [ -n "$revival_hold" ] || [ $((now - last_kick)) -lt "$kick_interval" ]; }; then
          # 次に何が起きるか分かるよう、起動し直しの時刻と切り替えの予告を 1 回だけ知らせる
          case " $notified " in *" revival "*) ;; *)
            notify "Conductor が復活待ちです (remote-control は居るが Connecting に達していません)。次に起動し直すのは $(hhmm "$next_kick_at") で、それでも戻らなければ新しいセッションに切り替えます"
            notified="$notified revival" ;;
          esac
        elif [ -z "$revival" ] && { [ "$episode_kicked" = 1 ] || [ $((now - last_kick)) -lt "$kick_interval" ]; }; then
          # 人間への知らせは同じ止まりの間に 1 回だけにし、起動し直しは下で 30 分おきに試し続ける
          case " $notified " in *" failed "*) ;; *)
            notify "起動し直しても戻りません (見えたこと: $reasons)。ログ: ${logPath}"
            notified="$notified failed" ;;
          esac
        fi
        if [ $((now - last_kick)) -lt "$kick_interval" ] || [ -n "$revival_hold" ]; then
          :
        elif [ -z "$body" ] && in_takeover; then
          # w1 の控えが引き継いでいる間は起動スクリプトが本体を立てずに待つのが正しい
          [ "$status" = takeover ] || log "見張り: w1 に引き継ぎの印があるため、起動し直しません"
          kind=takeover
        else
          ensure_loaded org.nixos.quartetto-conductor
          log "見張り: $service を起動し直します"
          if "$launchctl" kickstart -k "$service"; then
            # 止まりの起動し直しで予約の目的も果たすため、二重に起動し直さないよう予約を消す
            if [ -f "$restart_request" ]; then
              log "見張り: 止まりの起動し直しで予約も消します"
              clear_restart_request
            fi
          else
            log "起動し直しに失敗しました"
          fi
          case " $notified " in *" kick "*) ;; *)
            notify "Conductor が $(hhmm "$since") から止まっていたので起動し直しました (見えたこと: $reasons)"
            notified="$notified kick" ;;
          esac
          episode_kicked=1 last_kick=$now boot_at=$now strikes=0
        fi
      fi
    fi

    status=$kind
    save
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
    # 書類フォルダの許可を版ごとに聞き直されないよう、homebrew-cli-fixed-path.nix が置く版を含まない決まったパスから動かす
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
    resume=$(/bin/bash ${resumeCheck})
    resume_rc=$?
    # 止めた前の remote-control がフォルダを離すまで数分かかることがあり、その間は判定を進めずに待つ
    if [ "$resume_rc" = 3 ]; then
      log "前の Conductor がまだ動いているため、止まるのを待ちます"
      /bin/sleep 30
      exit 1
    fi
    sid=""
    case $resume in
      new) log "つなぎ直しが 2 回続けて環境の復活に至らなかったため、記録を退避して新しいセッションを作ります" ;;
      "") ;;
      *) sid=$resume ;;
    esac

    # bash 自身は書類フォルダの中身を読めない (LaunchAgent で ls が Operation not permitted) ため、cd は claude に置き換わる直前に行う
    cd ${repoDir} || exit 1
    if [ -n "$sid" ]; then
      log "前回のセッションにつなぎ直します"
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

  # 起動の直後だけでなく常に Conductor が動いているかを見るため、Conductor が落ちていても走る独立した仕事にする
  launchd.user.agents.quartetto-conductor-watch = {
    serviceConfig = {
      # log show と launchctl だけを使い書類フォルダに触らないため、macOS の bash でなくてもよいが他と揃える
      ProgramArguments = [
        "/bin/bash"
        "${watchScript}"
      ];
      # 1 分おきに 1 回走って終わる。様子はファイルに持ち越す
      StartInterval = 60;
      RunAtLoad = true;
      # Conductor と同じ gui ドメインの launchctl kickstart を使うため、ログイン済みの画面でだけ動かす
      LimitLoadToSessionType = "Aqua";
      # 人間と対話しない見張りなので、バックグラウンド扱いの資源制限でよい
      ProcessType = "Background";
      EnvironmentVariables = {
        # Conductor と同じ Hub に、中継エージェントと同じ自ホストのトークンで知らせる
        HOME = homeDir;
        QT_HUB_URL = relay.hubUrl;
        QT_HUB_TOKEN_FILE = tokenPath;
      };
      # 状態が変わったときと 1 時間に 1 回の正常だけを、Conductor のログに混ぜて時系列で追えるようにする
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
