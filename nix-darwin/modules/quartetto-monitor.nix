{
  config,
  lib,
  quartettoQtMonitor,
  quartettoQtMuse,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  relay = config.quartetto.relay;
  muse = "${quartettoQtMuse}/bin";
  logPath = "${homeDir}/Library/Logs/quartetto-monitor.log";
in
{
  # Runner は SSH のログインシェルの PATH に依存しないよう、この場所を直接呼ぶ。
  system.activationScripts.postActivation.text = lib.mkAfter ''
    /bin/mkdir -p ${homeDir}/.local/bin
    if [ -L ${homeDir}/.local/bin/qt-muse ] || [ ! -e ${homeDir}/.local/bin/qt-muse ]; then
      /bin/ln -sfn ${muse}/qt-muse ${homeDir}/.local/bin/qt-muse
    fi
  '';

  # MCP クライアントが未接続でも使用量の観測と通知を続ける。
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
      # 書類フォルダへのリンクをたどると、使用量の取得も監視結果の保存も止まる。
      PATH = "${muse}:${homeDir}/.local/node24/bin:${homeDir}/.local/bin:/opt/homebrew/bin:/etc/profiles/per-user/${username}/bin:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin";
      QT_CONNECTION_FILE = "${homeDir}/.config/quartetto/connection.json";
      QT_RELAY_HOST = relay.host;
      QT_HUB_URL = relay.hubUrl;
      # Console に Cloudflare の無料枠の使用量を出すため、Monitor が読み取りだけに使う。
      QT_CLOUDFLARE_TOKEN_FILE = "/run/secrets/cloudflare_api_token";
    };
    StandardOutPath = logPath;
    StandardErrorPath = logPath;
  };
}
