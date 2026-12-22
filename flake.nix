{
  description = "shuya の Mac 設定";

  inputs = {
    # nixpkgs（unstable）
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # nix-darwin: macOS システム設定管理
    nix-darwin = {
      url = "github:LnL7/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # home-manager: ユーザー環境管理
    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # brew-src は 7.0.21 以上必須: formula の API が Homebrew 7 系 DSL (bottle の manifest_sha256) を使うため 6 系では install が失敗する
    nix-homebrew = {
      url = "github:zhaofengli/nix-homebrew";
      inputs.brew-src = {
        url = "github:Homebrew/brew/7.0.21";
        flake = false;
      };
    };

    # sops-nix: 暗号化した secrets の配置
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # OpenClaw: 宣言的な OpenClaw パッケージと Home Manager module
    nix-openclaw = {
      url = "github:openclaw/nix-openclaw";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # 中継・端末登録・監視は Hub と同じ接続形式が必要なため同じ版から配る。
    quartetto = {
      url = "git+ssh://git@github.com/void2610/quartetto.git";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # 既存作業を分離する Runner を m5 だけで更新できるよう、中継や監視とは別に版を固定する。
    quartetto-runner = {
      url = "git+ssh://git@github.com/void2610/quartetto.git?rev=7aca3f5d30f96262618ca8cc3817f72c5279b740";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # server の Muse だけを更新できるように、中継・監視・Runner と配布元の版を分ける。
    quartetto-muse = {
      url = "git+ssh://git@github.com/void2610/quartetto.git?rev=7aca3f5d30f96262618ca8cc3817f72c5279b740";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # NixOS-WSL: Windows 機 (w1) の WSL2 を NixOS として宣言的に管理するためのモジュール。
    # Ubuntu + standalone home-manager ではシステム側 (sshd・ユーザー・sops) を宣言できないため NixOS にする
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nix-darwin,
      home-manager,
      nix-homebrew,
      sops-nix,
      nix-openclaw,
      quartetto,
      quartetto-runner,
      quartetto-muse,
      nixos-wsl,
    }:
    let
      # darwin 側は Apple Silicon Mac だけを管理対象にしている。
      system = "aarch64-darwin";
      insecurePackages = [
      ];
      # flake 全体で共通化する nixpkgs 設定。
      commonNixpkgsConfig = {
        allowUnfree = true;
        permittedInsecurePackages = insecurePackages;
      };
      # OpenClaw を pkgs 側に差し込む overlay。
      commonOverlays = [ nix-openclaw.overlays.default ];
      pkgs = import nixpkgs {
        inherit system;
        config = commonNixpkgsConfig;
        overlays = commonOverlays;
      };
      # Ubuntu 向け standalone home-manager の組み立ては home-linux 配下で管理する。
      homeConfigurations = import ./home-linux/mk-home-configurations.nix {
        inherit
          nixpkgs
          home-manager
          nix-openclaw
          commonNixpkgsConfig
          commonOverlays
          ;
      };
      # darwinConfigurations の組み立ては flake 直下から追い出して、
      # nix-darwin 配下で管理する。
      darwinConfigurations = import ./nix-darwin/mk-configurations.nix {
        inherit
          system
          nix-darwin
          home-manager
          nix-homebrew
          sops-nix
          nix-openclaw
          quartetto
          quartetto-runner
          quartetto-muse
          commonNixpkgsConfig
          commonOverlays
          ;
      };
      # NixOS (WSL) の組み立ては nixos 配下で管理し、flake 直下は薄く保つ。
      nixosConfigurations = import ./nixos/mk-configurations.nix {
        inherit
          nixpkgs
          nixos-wsl
          home-manager
          sops-nix
          nix-openclaw
          quartetto
          quartetto-muse
          commonNixpkgsConfig
          commonOverlays
          ;
      };
    in
    {
      # game/work/server の各ホスト構成。
      inherit darwinConfigurations;
      # ubuntu の standalone home-manager 構成。
      inherit homeConfigurations;
      # Windows 機の WSL で動く NixOS 構成。
      inherit nixosConfigurations;
      # `nix fmt` 用フォーマッタ (treefmt + nixfmt)。
      formatter = {
        aarch64-darwin = nixpkgs.legacyPackages.aarch64-darwin.nixfmt-tree;
        aarch64-linux = nixpkgs.legacyPackages.aarch64-linux.nixfmt-tree;
        # WSL (x86_64) の中からも `nix fmt` できるようにする。
        x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt-tree;
      };
    };
}
