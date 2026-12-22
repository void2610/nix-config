{
  nixpkgs,
  nixos-wsl,
  home-manager,
  sops-nix,
  nix-openclaw,
  quartetto,
  quartetto-muse,
  commonNixpkgsConfig,
  commonOverlays,
}:
let
  # ホスト固有の値と profile 対応はここから取得する。
  hostDefs = import ./hosts/default.nix;

  # Home Manager は WSL の利用ユーザーにだけ差し込む。
  # ユーザー環境は Ubuntu / Jetson と同じ home-linux 配下を使い回し、Linux 間で CLI 環境の差を作らない。
  homeManagerModule =
    cfg:
    { ... }:
    {
      home-manager = {
        # システムと同じ nixpkgs (allowUnfree・overlay 込み) を使い、評価を 1 回で済ませる。
        useGlobalPkgs = true;
        # パッケージを /etc/profiles 側に入れ、nixos-rebuild だけでユーザー環境まで揃うようにする。
        useUserPackages = true;
        # 既存の手置きファイルと衝突しても switch を止めず、退避して上書きする。
        backupFileExtension = "backup";
        # home-linux の standalone 構成と同じく OpenClaw の module を読めるようにしておく。
        sharedModules = [
          nix-openclaw.homeManagerModules.openclaw
        ];
        # home-linux/users/default.nix が引数で受け取る値を渡す。
        extraSpecialArgs = {
          inherit (cfg) profile username;
          homeDirectory = "/home/${cfg.username}";
        };
        users.${cfg.username} = {
          imports = [
            ../home-linux/users/default.nix
            (../home-linux/profiles + "/${cfg.profile}.nix")
          ];
        };
      };
    };

  # 1 ホスト分の nixosSystem を組み立てる。
  mkNixosConfiguration =
    configName:
    let
      cfg = hostDefs.hosts.${configName};
    in
    nixpkgs.lib.nixosSystem {
      specialArgs = {
        profile = cfg.profile;
        # w1 の SSH から他の端末への中継を呼べるようにする。
        quartettoQtRelay = quartetto.packages.${cfg.system}.qt-relay;
        # quartetto の flake が出す中継エージェント (RL-10)。モジュールから使う
        quartettoRelayAgent = quartetto.packages.${cfg.system}.relay-agent;
        # 端末で鍵を引き換える CLI は中継と同じ版にそろえる
        quartettoQtConnection = quartetto.packages.${cfg.system}.qt-connection;
        # Muse のブラウザは w1 で動かすので、固定した版の qt-muse を渡す
        quartettoQtMuse = quartetto-muse.packages.${cfg.system}.qt-muse;
      };
      modules = [
        # flake 共通の nixpkgs 設定 (allowUnfree など) を NixOS 側でもそのまま使う。
        {
          nixpkgs = {
            hostPlatform = cfg.system;
            config = commonNixpkgsConfig;
            overlays = commonOverlays;
          };
        }
        # WSL 上で NixOS を起動するための init・wsl.conf 生成をまとめて受け持つ。
        nixos-wsl.nixosModules.default
        # SSH 鍵などの secrets を Mac と同じ secrets/common.yaml から復号して置く。
        sops-nix.nixosModules.sops
        home-manager.nixosModules.home-manager
        (hostDefs.moduleFor configName)
        (homeManagerModule cfg)
      ];
    };
in
# hosts/default.nix に定義した全ホストから flake の出力を自動生成する。
builtins.mapAttrs (configName: _: mkNixosConfiguration configName) hostDefs.hosts
