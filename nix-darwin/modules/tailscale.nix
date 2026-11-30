{ lib, pkgs, ... }:
{
  # macOS の GUI 版では Tailscale SSH の受け側が sandbox 制約で動かない。
  # open source CLI と tailscaled を launchd 管理に切り替えて SSH 受付を有効にする。
  services.tailscale = {
    # ログイン前から Tailnet 接続を維持したいため常駐 daemon を有効にする。
    enable = true;
    # 利用パッケージを明示して、Homebrew cask ではなく nixpkgs 版の open source CLI を使う。
    package = pkgs.tailscale;
  };

  # nix-darwin はこれを /etc/static へのリンクにするが、tailscaled は /etc/resolver の外を指すリンクを開かず DNS の設定に失敗し続ける。同じ内容を tailscaled 自身が書くので任せる
  environment.etc."resolver/ts.net".enable = lib.mkForce false;
}
