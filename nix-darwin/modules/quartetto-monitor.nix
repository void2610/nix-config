{
  config,
  quartettoQtMonitor,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  relay = config.quartetto.relay;
  logPath = "${homeDir}/Library/Logs/quartetto-monitor.log";
in
{
  # 会話を停止する操作で監視や未配信の通知まで止めない。
  launchd.user.agents.quartetto-monitor.serviceConfig = {
    ProgramArguments = [ "${quartettoQtMonitor}/bin/qt-monitor" ];
    # 書類フォルダへのアクセス確認でログイン直後の起動が止まらないようにする。
    WorkingDirectory = homeDir;
    RunAtLoad = true;
    KeepAlive = true;
    # Hub に接続できない間は短時間に再起動を繰り返さない。
    ThrottleInterval = 30;
    ExitTimeOut = 60;
    # 利用量の確認にはログインユーザーの CLI と Hub の端末鍵が必要。
    EnvironmentVariables = {
      HOME = homeDir;
      USER = username;
      PATH = "${homeDir}/.local/node24/bin:${homeDir}/.local/bin:/opt/homebrew/bin:/etc/profiles/per-user/${username}/bin:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin";
      QT_CONNECTION_FILE = "${homeDir}/.config/quartetto/connection.json";
      QT_RELAY_HOST = relay.host;
      QT_HUB_URL = relay.hubUrl;
    };
    StandardOutPath = logPath;
    StandardErrorPath = logPath;
  };
}
