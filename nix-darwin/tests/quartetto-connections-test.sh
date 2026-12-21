#!/usr/bin/env bash
set -euo pipefail
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

# 実際のホスト定義を評価し、再起動で他のホストや用途の鍵に戻らないことを確かめる
nix eval --json "$repo#darwinConfigurations" --apply '
  hosts:
  let
    agents = name: hosts.${name}.config.launchd.user.agents;
    relay = name: (agents name).quartetto-relay-agent.serviceConfig.EnvironmentVariables;
    jobs = name: builtins.filter (x: builtins.match "quartetto-.*" x != null)
      (builtins.attrNames (agents name));
    monitor = (agents "server").quartetto-monitor.serviceConfig;
    env = monitor.EnvironmentVariables;
    activation = hosts.server.config.system.activationScripts.postActivation.text;
    muse = builtins.head (builtins.split ":" env.PATH);
    link = "/bin/ln -sfn ${muse}/qt-muse ${env.HOME}/.local/bin/qt-muse";
  in
    # 各端末の担当分と Worker プラグインの更新だけをログイン時に実行する。
    assert jobs "server" == [ "quartetto-monitor" "quartetto-relay-agent" "quartetto-worker-plugin" ];
    assert jobs "game" == [ "quartetto-relay-agent" "quartetto-runner" "quartetto-worker-plugin" ];
    assert jobs "work" == [ ];
    # ログインシェルからの SSH 中継も引き続き利用できること。
    assert builtins.replaceStrings [ "/bin/qt-relay " ] [ "" ] activation != activation;
    assert hosts.server.config.environment.etc ? "ssh/ssh_config.d/060-quartetto-relay.conf";
    assert builtins.all (name: !(agents name ? quartetto-monitor)) [ "game" "work" ];
    assert builtins.map builtins.baseNameOf monitor.ProgramArguments == [ "qt-monitor" ];
    assert builtins.match "/nix/store/[^:]+-quartetto-qt-muse-[^:]+/bin" muse != null;
    assert builtins.replaceStrings [ link ] [ "" ] activation != activation;
    assert monitor.WorkingDirectory == env.HOME && monitor.RunAtLoad && monitor.KeepAlive;
    assert monitor.ThrottleInterval >= 10 && monitor.ExitTimeOut >= 30;
    assert env.QT_RELAY_HOST == "m1" && env.QT_HUB_URL == (relay "server").QT_HUB_URL;
    assert env.QT_CONNECTION_FILE == (relay "server").QT_CONNECTION_FILE;
    assert builtins.all (key: builtins.match ".*TOKEN.*" key == null) (builtins.attrNames env);
    assert !(agents "work" ? quartetto-relay-agent);
    assert builtins.all (name:
      let env = relay name;
      in env.QT_RELAY_HOST == (if name == "game" then "m5" else "m1")
        && (builtins.baseNameOf env.QT_CONNECTION_FILE == "connection.json")
        && !(env ? QT_RELAY_TOKEN_FILE)
    ) [ "game" "server" ];
    true
'
nix eval --json "$repo#nixosConfigurations.wsl.config" --apply '
  config:
  let
    systemd = config.systemd;
    user = config.wsl.defaultUser;
    home = config.users.users.${user}.home;
    relay = systemd.services.quartetto-relay-agent.environment;
    jobs = attrs: builtins.filter (x: builtins.match "quartetto-.*" x != null)
      (builtins.attrNames attrs);
  in
    # 端末側で管理する Runner と重複する常駐処理やタイマーを追加しない。
    assert jobs systemd.user.services == [ ] && jobs systemd.user.timers == [ ];
    assert jobs systemd.services == [ "quartetto-relay-agent" ];
    assert relay.QT_RELAY_HOST == "w1";
    # ユーザーの SSH からは引き続き中継先に接続でき、配信用の鍵は本人だけが読める。
    assert builtins.elem "${home}/.ssh/quartetto/config" config.home-manager.users.${user}.programs.ssh.includes;
    assert config.sops.secrets.cloudflare_api_token.owner == user;
    assert config.sops.secrets.cloudflare_api_token.mode == "0600";
    assert builtins.baseNameOf relay.QT_CONNECTION_FILE == "connection.json";
    assert !(relay ? QT_RELAY_TOKEN_FILE);
    true
'
