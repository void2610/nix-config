{ lib, pkgs, ... }:
let
  # 2026-12-29 は再起動後に SleepDisabled が 0 に戻った。sleep 0 と Amphetamine が
  # 有効でも、外部画面が外れると閉じたフタでスリープし、通信で起きても約45秒で再び眠った。
  # 適用時と起動後の監視で同じ判定を使い、root が実行するコマンドの探索先を固定する。
  preventSleep = pkgs.writeShellScript "server-prevent-sleep" ''
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    ${builtins.readFile ../files/server-prevent-sleep.sh}
  '';
in
{
  # 起動直後やログイン前にも働くよう、GUI に依存しない server 専用のシステムデーモンにする。
  launchd.daemons.server-prevent-sleep = {
    # command を使うと nix-darwin が起動時に /nix/store のマウントを待つ。
    command = "${preventSleep}";
    serviceConfig = {
      # 再起動直後と、ログイン時などに別の処理が電源設定を書き換えた直後に検査する。
      RunAtLoad = true;
      WatchPaths = [ "/Library/Preferences/com.apple.PowerManagement.plist" ];
      # ファイルの置き換えで通知を取り逃しても、約45秒の一時復帰中に再検査できる間隔にする。
      StartInterval = 15;
      # 自分の書き込みでも通知される。短い間隔の連続起動は抑え、次の検査は読み取りだけで終える。
      ThrottleInterval = 2;
    };
  };

  # rebuild の途中でフタが閉じていても、デーモンの起動を待たずに設定を反映する。
  system.activationScripts.extraActivation.text = lib.mkAfter ''
    # 停電からの復旧後も無人で起動できるようにする。
    /usr/bin/pmset -a autorestart 1

    # ネットワーク越しの復帰経路を残す。
    /usr/bin/pmset -a womp 1

    # 画面ロックとアイドルスリープで CI の Unity が WindowServer 待ちになるのを防ぐ。
    /usr/bin/pmset -a displaysleep 0
    /usr/bin/pmset -a sleep 0

    # アイドル時間の設定とは別に、フタを閉じた場合のスリープ禁止も確認する。
    ${preventSleep}
  '';
}
