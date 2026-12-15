#!/usr/bin/env bash
set -euo pipefail
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

# 実行ホストを一つに絞り、Runner の終了を実行中の Worker に伝播させない
nix eval --json "$repo#darwinConfigurations" --apply '
  hosts:
  let
    agents = name: hosts.${name}.config.launchd.user.agents;
    runner = (agents "game").quartetto-runner.serviceConfig;
    env = runner.EnvironmentVariables;
  in
    assert builtins.all (name: !(agents name ? quartetto-runner)) [ "server" "work" ];
    assert builtins.map builtins.baseNameOf runner.ProgramArguments == [ "qt-runner" ];
    assert runner.RunAtLoad && runner.KeepAlive && runner.AbandonProcessGroup;
    assert runner.ThrottleInterval >= 10 && runner.ExitTimeOut >= 30;
    assert env.QT_RELAY_HOST == "m5" && env.QT_MUSE_CONTROL_HOST == "m1";
    assert env.QT_MUSE_SSH_HOST == "m1server";
    assert builtins.baseNameOf env.QT_CONNECTION_FILE == "connection.json";
    assert builtins.all (key: builtins.match ".*TOKEN.*" key == null) (builtins.attrNames env);
    true
'
