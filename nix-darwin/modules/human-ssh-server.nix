# 人間が m5 など別の Mac から m1 (server) に鍵で入れるよう、w1 と同じ公開鍵を sshd に登録する。
# nix-darwin は /etc/ssh/nix_authorized_keys.d/<user> を作り、sshd に AuthorizedKeysCommand で読ませる。
# quartetto-relay.nix の TrustedUserCAKeys (Hub の証明書) とは別の口なので、どちらも並存する。
# server 専用。work / game には入れない。
{ config, ... }:
{
  # w1 の WSL と同じ元 (nix-darwin/files/human-ssh-public-keys.nix) から取り、一覧を 1 か所に保つ
  users.users.${config.system.primaryUser}.openssh.authorizedKeys.keys =
    import ../files/human-ssh-public-keys.nix;
}
