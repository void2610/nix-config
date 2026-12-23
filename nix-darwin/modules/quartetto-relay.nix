# quartetto の SSH 中継 (設計正典 6.13、RL-08) を宣言的に管理するモジュール。
# 手で配置せず、このモジュールで sshd の前提・CA の信頼・エージェントの常駐をそろえる。
# 加えるのは m1 (server) と m5 (game) だけ。他ホストには入れない。
{
  config,
  lib,
  quartettoRelayAgent,
  quartettoQtConnection,
  quartettoQtGuiRun,
  ...
}:
let
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  relay = config.quartetto.relay;
in
{
  options.quartetto.relay = {
    # 中継での自ホスト名。Hub の executor の ssh_host と一致させる必要があるため、
    # ホスト定義 (hosts/default.nix) で明示する
    host = lib.mkOption {
      type = lib.types.enum [
        "m1"
        "m5"
      ];
      description = "中継での自ホスト名 (QT_RELAY_HOST)";
    };
    # エージェントの接続先。デプロイ済み Hub の URL を既定にする
    hubUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://quartetto-hub.void2610.workers.dev";
      description = "Hub の URL (QT_HUB_URL)";
    };
  };

  config = {
    # (0) quartetto の flake input を root でも取得できるようにする (FIX-17)。
    # darwin-rebuild は root で走るため、利用ユーザーの ~/.ssh/config にある
    # github 別名が見えず、git+ssh の取得が失敗する。鍵と接続先をシステム側の
    # ssh_config に書くことで、前準備なしで通るようにする
    environment.etc."ssh/ssh_config.d/050-quartetto-github.conf".text = ''
      # quartetto の取得用。root からも読めるよう、鍵は利用ユーザーの実パスで指す
      Host github.com
        User git
        IdentityFile ${homeDir}/.ssh/id_github_rsa
        IdentitiesOnly yes
        # root の known_hosts は空のため、利用ユーザーのものを共有して検証を通す
        UserKnownHostsFile ${homeDir}/.ssh/known_hosts
        StrictHostKeyChecking accept-new
    '';

    # (1) リモートログイン (sshd) を有効にする (FIX-18)。中継エージェントは
    # 127.0.0.1:22 へつなぐため、sshd が止まっていると中継が成立しない。
    # systemsetup -setremotelogin は権限不足で黙って失敗するため使わず、
    # launchctl で有効にし、22番が開いたことを確かめてから終わる
    system.activationScripts.postActivation.text = lib.mkAfter ''
      /bin/launchctl enable system/com.openssh.sshd
      /bin/launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
      ok=0
      for _ in $(/usr/bin/seq 1 15); do
        if /usr/bin/nc -z 127.0.0.1 22 2>/dev/null; then
          ok=1
          break
        fi
        /bin/sleep 1
      done
      if [ "$ok" != 1 ]; then
        echo "quartetto-relay: sshd が 22 番で待ち受けていません" >&2
        exit 1
      fi
      # qt-gui-run を利用ユーザーの ~/.local/bin に置く (FIX-27 (6))。
      # claude-local の start が GUI セッションでの起動をこの補助スクリプトに
      # 寄せており、SSH から決まったパスで呼べる必要がある
      /bin/mkdir -p ${homeDir}/.local/bin
      /bin/ln -sf ${quartettoQtGuiRun}/bin/qt-gui-run ${homeDir}/.local/bin/qt-gui-run
    '';

    # (2) CA の公開鍵を sshd が読む場所に置く。Hub が発行する証明書はこの鍵で
    # 署名されており、TrustedUserCAKeys でこの鍵を信頼して初めて受け入れられる (KEY-01)
    environment.etc."ssh/quartetto_ca.pub".source = ../files/quartetto_ca.pub;
    # 本体の sshd_config は汚さず、Include 先のドロップインで信頼設定だけを足す
    environment.etc."ssh/sshd_config.d/200-quartetto.conf".text = ''
      TrustedUserCAKeys /etc/ssh/quartetto_ca.pub
    '';

    # (3) 端末の登録と失効の確認を管理用トークンを配らずに行う
    environment.systemPackages = [ quartettoQtConnection ];

    # (4) 中継エージェントをログイン時に常駐させる (RL-01)。
    # 落ちたときも launchd が起こし直し、Hub への外向き接続を保ち続ける
    launchd.user.agents.quartetto-relay-agent = {
      serviceConfig = {
        # 設定ファイルの準備中に再起動を繰り返さないよう間隔を空ける
        ProgramArguments = [ "${quartettoRelayAgent}/bin/quartetto-relay-agent" ];
        ThrottleInterval = 15;
        RunAtLoad = true;
        KeepAlive = true;
        EnvironmentVariables = {
          QT_HUB_URL = relay.hubUrl;
          QT_RELAY_HOST = relay.host;
          # 端末の接続設定にある中継専用の鍵を使う
          QT_CONNECTION_FILE = "${homeDir}/.config/quartetto/connection.json";
        };
        StandardOutPath = "${homeDir}/Library/Logs/quartetto-relay-agent.log";
        StandardErrorPath = "${homeDir}/Library/Logs/quartetto-relay-agent.log";
      };
    };
  };
}
