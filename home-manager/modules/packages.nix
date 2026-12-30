{ pkgs, profile, ... }:
let
  claudeCodeUi = import ../../pkgs/claude-code-ui.nix { inherit pkgs; };
  uloopCli = import ../../pkgs/uloop-cli.nix { inherit pkgs; };
  # `clip <パス>` でテキスト・画像は中身を、それ以外はファイルそのものをクリップボードへ載せる自作コマンド。
  clip = import ../../pkgs/clip { inherit pkgs; };

  neofetch = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "neofetch";
    version = "7.1.0";

    src = pkgs.fetchFromGitHub {
      owner = "dylanaraps";
      repo = "neofetch";
      rev = version;
      hash = "sha256-ewLgOFTmUyl8JV/lpYmtwQuC43pR/SuMBPPzG3W8/EQ=";
    };

    dontBuild = true;

    installPhase = ''
      runHook preInstall
      install -Dm755 neofetch "$out/bin/neofetch"
      install -Dm644 neofetch.1 "$out/share/man/man1/neofetch.1"
      runHook postInstall
    '';

    meta = with pkgs.lib; {
      description = "Command-line system information tool written in bash";
      homepage = "https://github.com/dylanaraps/neofetch";
      license = licenses.mit;
      mainProgram = "neofetch";
      platforms = platforms.unix;
    };
  };
in
{
  home.packages = with pkgs; [
    age
    # alcove は配布元の GitHub リポジトリが 404 になったため、nix-darwin/modules/homebrew.nix の desktopCasks へ移行済み
    # melchior の CI (clang-format-22) と整形の判定をそろえる
    llvmPackages_22.clang-tools
    cmake
    colima
    dotnet-sdk
    claudeCodeUi
    clip
    delta
    docker-client
    docker-compose
    fd
    ghostscript
    ghq
    go-task
    imagemagick
    lazygit
    macism
    neofetch
    mermaid-cli
    tectonic
    neovim
    nodejs_22
    qemu
    restic
    uloopCli
    sops
    tree-sitter
    yarn
  ];

  # quartetto の Worker は PATH に ~/.local/node24/bin を足して Node 24 を探すため、PATH の nodejs_22 とは別にこの場所へ置く
  home.file.".local/node24".source = pkgs.nodejs_24;
}
