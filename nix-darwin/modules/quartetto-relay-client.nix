# server から他のマシンの SSH 中継を使えるようにする。
{
  config,
  lib,
  quartettoQtRelay,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
in
{
  # ssh の ProxyCommand は zsh -c で動き /etc/zshenv が PATH を作り直すため、作り直し後も残る ~/.local/bin に qt-relay を置く (RL-07)
  system.activationScripts.postActivation.text = lib.mkAfter ''
    /bin/mkdir -p ${homeDir}/.local/bin
    /bin/ln -sf ${quartettoQtRelay}/bin/qt-relay ${homeDir}/.local/bin/qt-relay
  '';

  # ~/.ssh/config は sops の ssh_config で上書きされるため、RL-07 が書く中継の区画は別のファイルにし、ssh の全体設定から読ませる (FIX-37)
  environment.etc."ssh/ssh_config.d/060-quartetto-relay.conf".text = ''
    Include ${homeDir}/.ssh/quartetto/config
  '';
}
