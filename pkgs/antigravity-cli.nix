{ pkgs }:
let
  # Mac の Homebrew の cask (antigravity-cli) と同じ版にそろえ、台ごとに Worker の挙動が食い違わないようにする。
  version = "1.5.28";
  build = "5974023193100288";
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "antigravity-cli";
  inherit version;

  src = pkgs.fetchurl {
    url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/${version}-${build}/linux-x64/cli_linux_x64.tar.gz";
    hash = "sha256-tkijm7q20VybhRY5XMWaFOOa5sPq0j3H+dmM/jc3FhM=";
  };

  sourceRoot = ".";
  nativeBuildInputs = [ pkgs.makeWrapper ];
  dontConfigure = true;
  dontBuild = true;
  # FHS の動的リンカ前提の配布バイナリは nixos/modules/base.nix の nix-ld で動かすので、ELF に手を入れない。
  dontPatchELF = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 antigravity "$out/libexec/antigravity-cli/antigravity"
    # 自己更新は nix の store を書き換えようとして失敗するため、cask のラッパーと同じく止める
    makeWrapper "$out/libexec/antigravity-cli/antigravity" "$out/bin/agy" \
      --set AGY_CLI_DISABLE_AUTO_UPDATE true
    runHook postInstall
  '';

  meta = {
    description = "Antigravity CLI (agy)";
    homepage = "https://antigravity.google/product/antigravity-cli";
    platforms = [ "x86_64-linux" ];
    mainProgram = "agy";
  };
}
