# quartetto の SSH 中継エージェントを w1 (NixOS-WSL) で常駐させるモジュール。
# 手本は Mac の nix-darwin/modules/quartetto-relay.nix で、常駐の仕組みだけを
# launchd から systemd に置き換える。Conductor の起こし直し・停止 (launchctl) は
# Linux には足さない (エージェント自身が Linux では断る)。
{
  config,
  quartettoRelayAgent,
  quartettoQtConnection,
  ...
}:
let
  username = config.wsl.defaultUser;
in
{
  # 端末の登録と失効の確認を管理用トークンを配らずに行う
  environment.systemPackages = [ quartettoQtConnection ];

  # 中継エージェントを常駐させる。落ちたときも systemd が起こし直し、
  # Hub への外向き接続を保ち続ける
  systemd.services.quartetto-relay-agent = {
    description = "Quartetto relay agent (w1)";
    # エージェントは WSL 内の sshd (2222 番) へつなぐため、sshd の後に起動する
    after = [ "sshd.service" ];
    wants = [ "sshd.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      # 本体は quartetto の flake が出す実行ファイル (RL-10)
      ExecStart = "${quartettoRelayAgent}/bin/quartetto-relay-agent";
      User = username;
      Restart = "always";
      RestartSec = 5;
    };
    environment = {
      QT_HUB_URL = "https://quartetto-hub.void2610.workers.dev";
      QT_RELAY_HOST = "w1";
      # 端末の接続設定にある中継専用の鍵を使う
      QT_CONNECTION_FILE = "${config.users.users.${username}.home}/.config/quartetto/connection.json";
      # WSL の sshd は 2222 番 (nixos/modules/sshd.nix)
      QT_RELAY_SSH_PORT = "2222";
    };
  };
}
