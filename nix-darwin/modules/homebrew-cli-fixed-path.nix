# 書類フォルダの許可 (TCC) は CLI の実行パスごとに付き、版ごとのパスの CLI では版が上がるたびに聞き直されるため、版を含まない決まったパスへ写す。
# CLI の一覧 (name・binary・brewBinary・caskDir・wrapper) を受け取り、1 つごとに写しの LaunchAgent を置く。
clis:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;

  # 1 つの CLI 分の LaunchAgent を作る。エージェント名・ログ・写し先は CLI 名から決める
  mkAgent =
    cli:
    let
      agentName = "${cli.name}-fixed-path";
      # ~/.local/bin は Claude Code のネイティブ版の置き場で、自己更新が版ごとのリンクに置き換えうるため避け、写し先は libexec の下にそろえる
      fixedDir = "${homeDir}/.local/libexec/${cli.name}";
      fixedBinary = "${fixedDir}/${cli.binary}";
      logPath = "${homeDir}/Library/Logs/${agentName}.log";
      # ラッパーの CLI は本体がラッパーの 2 つ上の版のフォルダにあるため、リンク先からそこをたどる
      resolveSource =
        if cli.wrapper then
          ''
            wrapper=$(/usr/bin/readlink -f ${cli.brewBinary} 2>/dev/null)
            src=""
            if [ -n "$wrapper" ]; then
              src="$(/usr/bin/dirname "$(/usr/bin/dirname "$wrapper")")/${cli.binary}"
            fi
          ''
        else
          "src=$(/usr/bin/readlink -f ${cli.brewBinary} 2>/dev/null)";

      syncScript = pkgs.writeShellScript "${agentName}-sync" ''
        log() { echo "$(/bin/date '+%Y-%m-%d %H:%M:%S') ${agentName}: $*"; }
        # Homebrew の入れ替えの途中で写さないよう、差し替えが終わるまで待つ
        /bin/sleep 20
        ${lib.removeSuffix "\n" resolveSource}
        if [ -z "$src" ] || [ ! -x "$src" ]; then
          log "${cli.brewBinary} が見つからないため写しません"
          exit 0
        fi
        # Homebrew が付けるダウンロードの印が残ると、launchd から起動した CLI が確認の画面で止まったままになる。Apple の公証を確かめたものだけ印を外す
        clear_download_mark() {
          /usr/bin/xattr -p com.apple.quarantine "$1" >/dev/null 2>&1 || return 0
          if /usr/bin/codesign --verify --strict --check-notarization -R='notarized' "$1" 2>/dev/null; then
            /usr/bin/xattr -d com.apple.quarantine "$1"
          else
            log "$1 の公証を確かめられず、ダウンロードの印を残しました"
          fi
        }
        if /usr/bin/cmp -s "$src" ${fixedBinary}; then
          clear_download_mark ${fixedBinary}
          exit 0
        fi
        /bin/mkdir -p ${fixedDir}
        tmp="${fixedBinary}.tmp.$$"
        # cp -c (APFS の複製) は元のファイルに WatchPaths の反応を起こしてしまうため普通に写す
        /bin/cp "$src" "$tmp" || { /bin/rm -f "$tmp"; log "$src を写せませんでした"; exit 1; }
        # 書きかけや壊れた本体を決まったパスに置かないよう、署名が通るものだけを差し替える
        if ! /usr/bin/codesign --verify --strict "$tmp" 2>/dev/null; then
          /bin/rm -f "$tmp"
          log "$src の写しの署名を確かめられず、差し替えませんでした"
          exit 1
        fi
        clear_download_mark "$tmp"
        # 動いている本体は古い中身を開いたまま動き続けられるよう、上書きでなく名前の付け替えで差し替える
        /bin/mv -f "$tmp" ${fixedBinary}
        log "$src を ${fixedBinary} に写しました"
      '';
    in
    {
      name = agentName;
      value = {
        serviceConfig = {
          ProgramArguments = [ "${syncScript}" ];
          # 初回の反映やログイン時にも写しを最新にする
          RunAtLoad = true;
          # brew の自動更新 (homebrew.nix の autoupdate) は nix の反映を経ないため、本体の差し替えを見張って写し直す
          WatchPaths = [
            cli.brewBinary
            cli.caskDir
          ];
          StandardOutPath = logPath;
          StandardErrorPath = logPath;
        };
      };
    };
in
{
  # 起動時と Homebrew が CLI を入れ替えたときに、決まったパスの本体を新しい版にそろえる
  launchd.user.agents = lib.listToAttrs (map mkAgent clis);
}
