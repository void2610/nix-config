{
  system,
  nix-darwin,
  home-manager,
  nix-homebrew,
  sops-nix,
  nix-openclaw,
  quartetto,
  quartetto-runner,
  quartetto-muse,
  commonNixpkgsConfig,
  commonOverlays,
}:
let
  # ホスト固有の値と profile 対応はここから取得する。
  hostDefs = import ./hosts/default.nix;

  # darwinSystem 側でも flake 共通の nixpkgs 設定をそのまま使う。
  nixpkgsModule = {
    nixpkgs = {
      config = commonNixpkgsConfig;
      overlays = commonOverlays;
    };
  };

  # Homebrew 自体は全ホストで有効化し、利用ユーザーだけホストごとに追従させる。
  nixHomebrewModule =
    { config, ... }:
    {
      nix-homebrew = {
        enable = true;
        enableRosetta = false;
        user = config.system.primaryUser;
        autoMigrate = true;
      };
    };

  # Home Manager は primaryUser に対してだけ差し込み、
  # profile ごとの user 設定ファイルを読み込む。
  homeManagerModule =
    profile:
    { config, ... }:
    let
      username = config.system.primaryUser;
      homeDirectory = config.users.users.${username}.home;
    in
    {
      home-manager = {
        useGlobalPkgs = true;
        useUserPackages = true;
        backupFileExtension = "backup";
        sharedModules = [
          nix-openclaw.homeManagerModules.openclaw
        ];
        extraSpecialArgs = {
          inherit profile;
          inherit homeDirectory username;
        };
        users.${username} = {
          imports = [
            ../home-manager/users/default.nix
            (../home-manager/profiles + "/${profile}.nix")
          ];
        };
      };
    };

  # 1 ホスト分の darwinSystem を組み立てる。
  mkDarwinConfiguration =
    configName:
    let
      cfg = hostDefs.hosts.${configName};
    in
    nix-darwin.lib.darwinSystem {
      inherit system;
      specialArgs = {
        profile = cfg.profile;
        # quartetto の flake が出す中継エージェント (RL-10)。モジュールから使う
        quartettoRelayAgent = quartetto.packages.${system}.relay-agent;
        # 端末で鍵を引き換える CLI は中継と同じ版にそろえる
        quartettoQtConnection = quartetto.packages.${system}.qt-connection;
        # 依頼と実行の契約を一致させるため同じ版から両方を取る
        quartettoQtRequest = quartetto.packages.${system}.qt-request;
        # m5 だけが停滞観測に対応した Runner を必要とするため、他の構成は共通版を維持する。
        quartettoQtRunner =
          (if configName == "game" then quartetto-runner else quartetto).packages.${system}.qt-runner;
        # Hub と同じ通知形式を読む監視を、Runner と同じリビジョンで配る
        quartettoQtMonitor = quartetto.packages.${system}.qt-monitor;
        # server の監視と SSH 経由の Runner が同じ Muse を使い、他のホストの版は変えない。
        quartettoQtMuse =
          (if configName == "server" then quartetto-muse else quartetto).packages.${system}.qt-muse;
        # quartetto の flake が出す qt-gui-run (FIX-27)。モジュールから使う
        quartettoQtGuiRun = quartetto.packages.${system}.qt-gui-run;
        # quartetto の flake が出す qt-relay (FIX-32)。m1 の Conductor が m5 への ssh に使う
        quartettoQtRelay = quartetto.packages.${system}.qt-relay;
      };
      modules = [
        nixpkgsModule
        (hostDefs.moduleFor configName)
        nix-homebrew.darwinModules.nix-homebrew
        nixHomebrewModule
        sops-nix.darwinModules.sops
        home-manager.darwinModules.home-manager
        (homeManagerModule cfg.profile)
      ];
    };
in
# hosts/default.nix に定義した全ホストから flake の出力を自動生成する。
builtins.mapAttrs (configName: _: mkDarwinConfiguration configName) hostDefs.hosts
