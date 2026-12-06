# 書類フォルダの許可 (TCC) は CLI の実行パスごとに付き、版ごとのパスの claude では版が上がるたびに聞き直されるため、版を含まない決まったパスへ写す。
{ config, pkgs, ... }:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  # ~/.local/bin は Claude Code のネイティブ版の置き場で、自己更新が版ごとのリンクに置き換えうるため避ける
  fixedDir = "${homeDir}/.local/libexec/claude-code";
  fixedClaude = "${fixedDir}/claude";
  brewClaude = "/opt/homebrew/bin/claude";
  logPath = "${homeDir}/Library/Logs/claude-code-fixed-path.log";

  syncScript = pkgs.writeShellScript "claude-code-fixed-path-sync" ''
    log() { echo "$(/bin/date '+%Y-%m-%d %H:%M:%S') claude-code-fixed-path: $*"; }
    # Homebrew の入れ替えの途中で写さないよう、差し替えが終わるまで待つ
    /bin/sleep 20
    src=$(/usr/bin/readlink -f ${brewClaude} 2>/dev/null)
    if [ -z "$src" ] || [ ! -x "$src" ]; then
      log "${brewClaude} が見つからないため写しません"
      exit 0
    fi
    if /usr/bin/cmp -s "$src" ${fixedClaude}; then
      exit 0
    fi
    /bin/mkdir -p ${fixedDir}
    tmp="${fixedClaude}.tmp.$$"
    # cp -c (APFS の複製) は元のファイルに WatchPaths の反応を起こし、Conductor の見張りが起動し直してしまうため普通に写す
    /bin/cp "$src" "$tmp" || { /bin/rm -f "$tmp"; log "$src を写せませんでした"; exit 1; }
    # 書きかけや壊れた本体を決まったパスに置かないよう、署名が通るものだけを差し替える
    if ! /usr/bin/codesign --verify --strict "$tmp" 2>/dev/null; then
      /bin/rm -f "$tmp"
      log "$src の写しの署名を確かめられず、差し替えませんでした"
      exit 1
    fi
    # 動いている claude は古い中身を開いたまま動き続けられるよう、上書きでなく名前の付け替えで差し替える
    /bin/mv -f "$tmp" ${fixedClaude}
    log "$src を ${fixedClaude} に写しました"
  '';
in
{
  # 起動時と Homebrew が claude を入れ替えたときに、決まったパスの本体を新しい版にそろえる
  launchd.user.agents.claude-code-fixed-path = {
    serviceConfig = {
      ProgramArguments = [ "${syncScript}" ];
      # 初回の反映やログイン時にも写しを最新にする
      RunAtLoad = true;
      # brew の自動更新 (homebrew.nix の autoupdate) は nix の反映を経ないため、本体の差し替えを見張って写し直す
      WatchPaths = [
        brewClaude
        "/opt/homebrew/Caskroom/claude-code@latest"
      ];
      StandardOutPath = logPath;
      StandardErrorPath = logPath;
    };
  };
}
