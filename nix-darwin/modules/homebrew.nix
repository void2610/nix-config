{
  profile,
  config,
  pkgs,
  ...
}:
let
  commonBrews = [
    # macOS には GNU coreutils の timeout が無いため、単体実装を入れる
    "aisk/tap/timeout"
    "bat"
    "biome"
    # Claude Code の channel プラグイン (Discord 等) の MCP サーバーが Bun で動くため
    "bun"
    "eza"
    "ninja"
    "ffmpeg"
    "fzf"
    "go"
    "git"
    "git-lfs"
    "jq"
    "just"
    "mas"
    "openssl@3"
    "pet"
    "pnpm"
    "rclone"
    "ripgrep"
    "rust"
    "swiftformat"
    "terminal-notifier"
    "uv"
    "yazi"
    "zellij"
    "zig"
    "zlib"
    "zoxide"
  ];

  commonTaps = [
    "aisk/tap"
  ];

  commonCasks = [
    "battery"
    "bitwarden"
    "blender"
    "claude-code@latest"
    "codex"
    "font-jetbrains-mono-nerd-font"
    "font-plemol-jp-nf"
    "google-chrome"
    "ghostty"
    "karabiner-elements"
    "linearmouse"
  ];

  desktopCasks = commonCasks ++ [
    "alt-tab"
    "appcleaner"
    "arc"
    "displaylink"
    "hiddenbar"
    "keycastr"
    "raycast"
    "spotify"
    "the-unarchiver"
    "visual-studio-code"
  ];

  # Melchior 関連プロジェクトの依存
  melchiorBrews = [
    "python@3.12"
    "pinocchio"
    "coal"
    "cmake"
    "pkg-config"
    "make"
    "boost"
    "assimp"
    "opencv@4"
    "vulkan-loader"
    "vulkan-headers"
    "molten-vk"
    # polaris の rl の物理 (MuJoCo-MLX-Cpp の MKX) が実行時に glslangValidator でシェーダをコンパイルするため
    "glslang"
    "glfw"
    "glew"
    "freetype"
    "glm"
    "vtk"
    "flann"
    "pcl"
    "bullet"
    "lcov"
    "tracy"
    "apache-arrow"
    # polaris の scripts/setup_libraries.sh が入れるもの。宣言に無いと activation の zap で消え、cpolaris の configure が落ちる
    "ffmpeg"
    "octomap"
    "utf8cpp"
    "libserialport"
    "libomp"
    # Taskfile の `task pylint` が呼ぶ Python 静的解析。CI と同じ検査をローカルで再現するために必要
    "pyright"
    "ruff"
  ];

  # Docker daemon のローカル環境。
  # Docker Desktop は業務利用ライセンスが面倒なため、Lima ベースの colima で代替する。
  dockerBrews = [
    "colima"
    "docker"
    "docker-buildx"
    "shellcheck"
  ];

  workOnlyBrews = [
    "awscli"
  ];

  commonMasApps = {
    "Amphetamine" = 937984704;
  };

  desktopMasApps = commonMasApps // {
    "RunCat" = 1429033973;
  };

  # プロファイルごとの brews / casks / masApps / taps をまとめて宣言する。
  # 末尾の selector がここから profile に対応する 1 エントリを引く。
  profiles = {
    game = {
      # Unity YAML のセマンティック diff CLI (lazygit の externalDiffCommand から使用)
      brews = [ "hashiiiii/tap/prefablens" ];
      casks = desktopCasks ++ [
        "affinity"
        # Google Pro プランの Gemini を quartetto の Worker が Antigravity CLI (agy) から使うため
        "antigravity-cli"
        "discord"
        "obs"
        "sf-symbols"
        "surge-xt"
        "sikarugir-app/sikarugir/sikarugir"
        "steam"
        "typeless"
        "unity-hub"
      ];
      masApps = desktopMasApps // {
        "Xcode" = 497799835;
      };
      taps = [
        "hashiiiii/tap"
        "sikarugir-app/sikarugir"
      ];
    };

    work = {
      brews = melchiorBrews ++ dockerBrews ++ workOnlyBrews;
      casks = desktopCasks ++ [
        # Tailscale SSH を受ける必要がないため GUI 版を使う。game・server は tailscale.nix の tailscaled を使う。
        "tailscale-app"
        "freecad"
        "session-manager-plugin"
        "tigervnc"
      ];
      masApps = desktopMasApps;
      taps = [ ];
    };

    server = {
      # shinkyo の画面を Cloudflare Tunnel で公開する
      brews = [ "cloudflared" ];
      casks = commonCasks ++ [
        # Google Pro プランの Gemini を quartetto の Worker が Antigravity CLI (agy) から使うため
        "antigravity-cli"
        "element"
        "unity-hub"
      ];
      masApps = commonMasApps;
      taps = [ ];
    };
  };

  selected =
    profiles.${profile}
      or (throw "homebrew.nix: 未知の profile \"${profile}\" です (有効: ${toString (builtins.attrNames profiles)})");
in
{
  # Homebrew の PATH を対話シェル (/etc/zshrc) だけでなく全部のシェル (/etc/zshenv) で前に出す。非対話のシェル (エディタやエージェントが起こすコマンド・フック) で python3 などが /usr/bin の古い版になるため
  programs.zsh.shellInit = ''
    eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || true)"
  '';

  homebrew = {
    enable = true;

    # darwin-rebuild 実行時に Homebrew 側の cask と formula も更新し、
    # latest チャンネルを追う claude-code@latest を手動の brew upgrade なしで最新化するため有効にする。
    onActivation.cleanup = "zap";
    # Homebrew の宣言状態を再適用するたびに更新確認も走らせ、
    # brew 管理パッケージだけ古いまま残る運用ズレを防ぐため有効にする。
    onActivation.upgrade = true;
    # upgrade の前に formula の API を取り直す。古い API のままだと依存先 (ffmpeg) だけが上がり、それに合わせて作り直された依存元 (opencv@4) が上がらず壊れる
    onActivation.autoUpdate = true;
    # Homebrew の自動更新はログイン時などに勝手に走らせず、
    # darwin-rebuild のタイミングに更新契機を寄せて挙動を読みやすくする。
    global.autoUpdate = false;

    brews = commonBrews ++ selected.brews;
    casks = selected.casks;
    masApps = selected.masApps;
    taps = commonTaps ++ selected.taps;
  };

  # 非公式 tap の trust 登録を宣言管理する。Homebrew が trust.json を書き戻す際に nix store へのリンクを拒否するため、リンクでなく実ファイルとしてコピー配置する。
  home-manager.users.${config.system.primaryUser} =
    { lib, ... }:
    let
      trustJson = pkgs.writeText "trust.json" (
        builtins.toJSON { trustedtaps = map (tap: tap.name) config.homebrew.taps; }
      );
    in
    {
      home.activation.homebrewTrustStore = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run install -Dm600 ${trustJson} "$HOME/.homebrew/trust.json"
      '';
    };
}
