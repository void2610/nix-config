{ config, ... }:
let
  username = config.wsl.defaultUser;
  homeDir = config.users.users.${username}.home;
in
{
  sops = {
    # age 鍵は WSL 内の root 領域に置く。Windows 側の %USERPROFILE%\.config\sops\age\keys.txt から
    # windows/bootstrap-wsl.ps1 がコピーする。/mnt/c は起動直後の活性化時点でまだ見えないことがあるため直接は参照しない
    age.keyFile = "/var/lib/sops-nix/key.txt";
    defaultSopsFile = ../../secrets/common.yaml;
    defaultSopsFormat = "yaml";

    secrets = {
      # w1 で Hub と Console を配信するユーザーだけに Workers と D1 の更新を許す。
      cloudflare_api_token = {
        owner = username;
        mode = "0600";
      };

      # GitHub への SSH 鍵。非公開の quartetto や dotfiles の取得、push に使う。
      # ssh_config は Mac 向けの記述 (UseKeychain など) を含みうるため配らず、Linux 側は home-linux/profiles/wsl.nix で書く
      ssh_id_github_rsa = {
        path = "${homeDir}/.ssh/id_github_rsa";
        owner = username;
        group = "users";
        # 秘密鍵なので利用ユーザー以外から読めないようにする。ssh も 600 でないと鍵を拒否する
        mode = "600";
      };
    };
  };

  # host key が無いと git+ssh の flake 入力 (quartetto) を取れないため、GitHub が公開する鍵を固定する
  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  # sops-nix は配置先の親ディレクトリを root 所有で作るため、先に ~/.ssh を利用ユーザー所有で作っておく。
  # root 所有のままだと Home Manager が ~/.ssh/config を書けず、ssh も権限エラーで設定を拒否する
  system.activationScripts.sshDirForSecrets = {
    deps = [ "users" ];
    text = ''
      install -d -m 700 -o ${username} -g users ${homeDir}/.ssh
    '';
  };
  # 上の ~/.ssh 作成を secrets の配置より前に必ず走らせる。
  system.activationScripts.setupSecrets.deps = [ "sshDirForSecrets" ];

  # sops-nix が SSH 秘密鍵の末尾改行を落とし、OpenSSH が鍵を読めなくなる (Mac の secrets.nix と同じ問題)。
  # NixOS では起動のたびに活性化スクリプトが走るので、secrets の配置直後にリンクを末尾改行付きの実ファイルへ置き換える
  system.activationScripts.fixSshKeyNewline = {
    deps = [ "setupSecrets" ];
    text = ''
      target="${homeDir}/.ssh/id_github_rsa"
      if [ -L "$target" ]; then
        real=$(readlink -f "$target")
        unlink "$target"
        cat "$real" > "$target"
        echo "" >> "$target"
        chown ${username}:users "$target"
        chmod 600 "$target"
      fi
    '';
  };
}
