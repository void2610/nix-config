# Windows 機 (w1) の宣言。apply-admin.ps1 / apply-user.ps1 がこの値に収束させる。
# Nix では Windows 本体を管理できないため、値はここに集め、スクリプトは何度流しても同じ状態になるよう冪等に書く。
@{
  # Tailscale 名と WSL 側の networking.hostName (nixos/hosts/default.nix) を揃えるため、コンピューター名を固定する。
  # 既定の "-" のままだと Tailscale が意味のない名前を割り当て、SSH 先を指定しにくい
  ComputerName = 'w1'

  # winget で入れるもの。GUI 前提の Unity Hub、外から入るための Tailscale、自動ログイン設定用の Autologon、
  # Windows 側で非公開リポジトリを clone しランナー登録トークンを発行するための gh を入れる。
  # Unity Hub 4 は MSIX になり headless のコマンドを持たないため、Editor の導入は単体の Unity CLI で行う
  Packages = @(
    'Git.Git'
    'GitHub.cli'
    'Tailscale.Tailscale'
    'Unity.UnityHub'
    'Unity.CLI'
    'Microsoft.Sysinternals.Autologon'
  )

  # Windows Update の自動再起動を避ける時間帯 (最大 18 時間)。Worker と CI が動く日中から深夜までを守る
  ActiveHours = @{ Start = 8; End = 2 }

  Unity = @{
    # particle-culture が要求するバージョン。BOOTSTRAP.md の手動復元と同じ
    Version = '6000.3.10f1'
    # Hub CLI の install はリリース一覧に無い版だと changeset が要るため固定する
    Changeset = 'e35f0c77bd8e'
    # 既定の Program Files は書き込みに管理者権限が要り、Hub が版の追加ごとに UAC を出すため、利用ユーザーが書ける場所に置く
    EditorRoot = 'C:\Unity\Editors'
    # 常駐させる Editor のプロジェクト。Library を SSD に置くため C: (ghq の root) に clone する。D: は HDD なので使わない
    ProjectPath = 'C:\Users\izumi\Documents\GitHub\particle-culture'
  }

  # WSL の Worker が Windows の Editor を操作するための uloop (Windows 版 dispatcher)。
  # Editor は Windows の名前付きパイプで待ち受けるので、WSL からはこの exe を interop で起動する。
  # 置き場はユーザー名を含まない固定パスにし、home-linux/profiles/wsl.nix から同じパスで指せるようにする
  Uloop = @{
    # Mac 側 (pkgs/uloop-cli.nix) と同じ版に揃える
    Version = '3.8.2'
    # 公式リリースの uloop-dispatcher-windows-amd64.zip.sha256 の値
    Sha256 = '72680ecf312b66f77913ca653f784f47c07dc6d9bef5ddbb531ef95ac3a06771'
    Dir = 'C:\Unity\uloop'
  }

  # WSL の Worker が LiminalPalette の Editor を操作する CLI (liminal-cli の Windows 版)。
  # Windows 版なら cwd が Windows のパスで渡り、トークン (%USERPROFILE%\.liminal-palette\token) と Editor の projectPath がそのまま合うので、
  # uloop と同じく apply-user.ps1 がユーザー名を含まない固定パスに置き、WSL からは interop で起こす (home-linux/profiles/wsl.nix の liminal)。
  # パッケージ同梱の Python 版は liminal-palette 0.4.0 で消え、この単体のバイナリに移った
  Liminal = @{
    # 公式リリースの最新 (Mac では Editor の Install CLI が最新を入れるので、それにそろえる)
    Version = '0.2.2'
    # 公式リリースの liminal-x86_64-pc-windows-msvc.exe の sha256
    Sha256 = '590cd6c5368badf546733db471bf872784055b895ca755c9800dfef134f0bea8'
    Dir = 'C:\Unity\liminal'
  }

  # uloop V2 のプロジェクト (uLoopMCP 2.x) は、Windows 版の dispatcher が Windows 側の npm.cmd で uloop-cli を起こすため Node 22 以上が要る。
  # 管理者の要らない公式の zip を、uloop と同じくユーザー名を含まない固定パスに置く (WSL の uloop・unity-open から同じパスで指す)。
  # 利用ユーザーの Path にも足し、Windows 側で開いた Editor やシェルからも見えるようにする
  Node = @{
    # 22 系の LTS (Jod) の最新
    Version = '22.23.5'
    # 公式の SHASUMS256.txt の node-v<版>-win-x64.zip の値
    Sha256 = '4a191082e9706866830379d577d2cc8a50c776fcd9436a8d061b063ed0d9a0e3'
    Dir = 'C:\Unity\node'
  }

  Wsl = @{
    Distro = 'NixOS'
    # NixOS-WSL の公式リリース。sha256 は公開されている nixos.wsl.sha256 の値
    Release = '2605.7.2'
    Sha256 = 'e7180ad555fdcb8e1e057e2ef056de467603a5e502ff8531053738371be3f6b9'
    # 仮想ディスクも SSD に置く。nix store とビルドは I/O が多い
    Location = 'C:\WSL\NixOS'
    # WSL 内 sshd の待ち受け番号。nixos/modules/sshd.nix と揃える
    SshPort = 2222
    # RAM 16GB を Unity Editor・CI の Unity と分け合うため上限を付ける。無制限だと WSL がページキャッシュで抱え込む
    MemoryGB = 6
    # nixos-rebuild の対象 (flake.nix の nixosConfigurations)
    FlakeTarget = 'wsl'
    # WSL の既定ユーザー。nixos/hosts/default.nix の username と揃える
    User = 'shuya'
  }

  Runner = @{
    Dir = 'C:\actions-runner'
    # actions/runner の公式リリース。sha256 はリリースノートに載っている値
    Version = '2.338.2'
    Sha256 = 'a1f17aa987fc8158bc7521d284912267a0d01b7c2c4684b33c86783b5e8221cc'
    # Mac の github-runner-server.nix と同じく、組織配下のリポジトリから共通で拾える org スコープにする
    Url = 'https://github.com/void2610-org'
    Org = 'void2610-org'
    Name = 'w1'
    # Mac (m1) と同じく 4 つを同時に動かす。2 つ目以降は名前に -2 から、置き場に -2 から番号を付ける (w1-2、C:\actions-runner-2)
    Count = 4
    # workflow 側は runs-on: [self-hosted, windows, unity] で選ぶ
    Labels = 'windows,x64,unity'
  }
}
