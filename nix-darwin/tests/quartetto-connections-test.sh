#!/usr/bin/env bash
set -euo pipefail
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

# 実際のホスト定義を評価し、再起動で他のホストや用途の鍵に戻らないことを確かめる
nix eval --json "$repo#darwinConfigurations" --apply '
  hosts:
  let
    agents = name: hosts.${name}.config.launchd.user.agents;
    relay = name: (agents name).quartetto-relay-agent.serviceConfig.EnvironmentVariables;
    conductor = name: (agents "server").${name}.serviceConfig.EnvironmentVariables;
  in
    assert !(agents "work" ? quartetto-relay-agent);
    assert builtins.all (name:
      let env = relay name;
      in env.QT_RELAY_HOST == (if name == "game" then "m5" else "m1")
        && (builtins.baseNameOf env.QT_CONNECTION_FILE == "connection.json")
        && !(env ? QT_RELAY_TOKEN_FILE)
    ) [ "game" "server" ];
    assert builtins.all (name: builtins.baseNameOf (conductor name).QT_HUB_TOKEN_FILE == "hub")
      [ "quartetto-conductor" "quartetto-conductor-watch" ];
    true
'
nix eval --json "$repo#nixosConfigurations.wsl.config.systemd" --apply '
  systemd:
  let
    relay = systemd.services.quartetto-relay-agent.environment;
    conductor = systemd.user.services.quartetto-conductor.environment;
  in
    assert relay.QT_RELAY_HOST == "w1" && conductor.QT_RELAY_HOST == "w1";
    assert builtins.baseNameOf relay.QT_CONNECTION_FILE == "connection.json";
    assert !(relay ? QT_RELAY_TOKEN_FILE);
    assert builtins.baseNameOf conductor.QT_HUB_TOKEN_FILE == "hub";
    true
'
