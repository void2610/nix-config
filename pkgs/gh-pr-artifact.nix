{ pkgs }:
# go.mod が go 1.27 を要求するので、既定の go (1.26) ではなく 1.27 の builder で組む
pkgs.buildGo127Module rec {
  pname = "gh-pr-artifact";
  version = "0.5.1";

  src = pkgs.fetchFromGitHub {
    owner = "github";
    repo = "gh-pr-artifact";
    rev = "v${version}";
    hash = "sha256-dhGbMOHe7HMd13Tw+r9sNnRVd/uQ0Awl8AHurOLXfho=";
  };

  vendorHash = "sha256-LBa/sMpbPbgMGct6BkKrjWm6QEHM/9PDikChx+ZNSKs=";

  subPackages = [ "." ];

  meta = {
    description = "gh CLI extension for Pull Request Artifacts";
    homepage = "https://github.com/github/gh-pr-artifact";
    license = pkgs.lib.licenses.mit;
    mainProgram = "gh-pr-artifact";
  };
}
