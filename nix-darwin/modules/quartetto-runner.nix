{
  config,
  lib,
  quartettoQtRequest,
  quartettoQtRunner,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  relay = config.quartetto.relay;
  muse = config.quartetto.runner.muse;
  logPath = "${homeDir}/Library/Logs/quartetto-runner.log";
in
{
  # 操作ホストを設定していない Mac では Muse の依頼を引き受けない
  options.quartetto.runner.muse = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.submodule {
        options = {
          host = lib.mkOption { type = lib.types.str; };
          sshHost = lib.mkOption { type = lib.types.str; };
        };
      }
    );
    default = null;
    description = "Muse にログインしているホストの ID と SSH 接続名";
  };

  config = {
    # 常駐プロセスと手元の CLI で同じ起動形式を使う
    environment.systemPackages = [
      quartettoQtRequest
      quartettoQtRunner
    ];

    # GUI と CLI の認証をログインした本人のセッションで利用する
    launchd.user.agents.quartetto-runner.serviceConfig = {
      # このユーザーの権限で調べた作業先と Console の実行許可を割り当て条件にする
      ProgramArguments = [
        "${quartettoQtRunner}/bin/qt-runner"
        "--managed"
      ];
      RunAtLoad = true;
      KeepAlive = true;
      ThrottleInterval = 15;
      # 終了時の報告を待ち、再起動をまたいで同じ Worker を追跡する
      ExitTimeOut = 300;
      AbandonProcessGroup = true;
      EnvironmentVariables = {
        HOME = homeDir;
        USER = username;
        PATH = "${homeDir}/.local/node24/bin:${homeDir}/.local/bin:/opt/homebrew/bin:/etc/profiles/per-user/${username}/bin:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin";
        QT_CONNECTION_FILE = "${homeDir}/.config/quartetto/connection.json";
        QT_RELAY_HOST = relay.host;
        QT_HUB_URL = relay.hubUrl;
      }
      // lib.optionalAttrs (muse != null) {
        QT_MUSE_CONTROL_HOST = muse.host;
        QT_MUSE_SSH_HOST = muse.sshHost;
      };
      StandardOutPath = logPath;
      StandardErrorPath = logPath;
    };
  };
}
