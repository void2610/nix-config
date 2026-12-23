# nix-darwin/modules/

macOS システム設定の共通モジュール群。

- `base.nix`: 他モジュールをまとめてインポートする中間層
- `defaults.nix`: macOS UI/UX 設定
- `nix-core.nix`: Nix 設定
- `security.nix`: セキュリティ設定
- `secrets.nix`: sops-nix による secrets 配置
- `homebrew.nix`: Homebrew パッケージ管理（profile 別に分岐）
- `melchior/`: Melchior 開発用 C++ ビルド依存（work のみ）
- `claude-desktop.nix`: Claude デスクトップアプリの cask と常駐の LaunchAgent（game・server）。アプリは自己更新で終了したあと ShipIt が launchd の外で起動し直すので、本体を直接起動するだけでは更新のたびに見張りが外れる。LaunchAgent は見張りのスクリプトを動かし、本体が動いていれば待ち、いなければ起動する
- `homebrew-cli-fixed-path.nix`: Homebrew の CLI の一覧を受け取り、本体を版を含まない決まったパス (`~/.local/libexec/claude-code/claude`、`~/.local/libexec/antigravity-cli/antigravity`) に写す LaunchAgent を CLI ごとに置く（game・server）。書類フォルダの許可 (TCC) は CLI の実行パスごとに付くため、版ごとのパス (`Caskroom/<cask>/<版>/…`) から動かすと版が上がるたびに聞き直される。起動時と Homebrew の差し替え時に写し直し、入っていない CLI は写さずにログへ 1 行書いて終わる。Homebrew が付けるダウンロードの印 (`com.apple.quarantine`) が残ると、launchd から起動した CLI は確認の画面が閉じられるまで始まらないので、Apple の公証を確かめたうえで写しから外す。ログは `~/Library/Logs/<CLI 名>-fixed-path.log`
- `tailscale.nix`: nixpkgs の tailscaled を launchd で常駐させる（game・server）。GUI 版は sandbox 制約で Tailscale SSH を受けられないため、この 2 台は cask の tailscale-app を入れない
- `quartetto-relay.nix` は game と server の SSH 中継を常駐させる。`qt-connection join <招待ファイル>` でホストごとに `relay` と `hub` の鍵を登録する。中継は `~/.config/quartetto/connection.json` の `relay` を使い、登録状態は `qt-connection check relay` で確かめる。
- `quartetto-runner.nix` は game のログインユーザーで `qt-runner --managed` を常駐させる。実行許可と作業先は Console の「リソース」で管理し、Runner が自身の権限で使える作業コピーを報告する。CLI はこの Mac で起動し、Muse の操作だけを指定した接続先で実行する。Runner が再起動しても実行中の Worker は終了させない。ログは `~/Library/Logs/quartetto-runner.log`。
- server と Windows の WSL では Quartetto の端末用インストーラーで Runner を管理する。中継は引き続きシステム側で管理する。同じ端末で Runner を二重に自動起動しない。
- `quartetto-monitor.nix` は server のログイン時に `qt-monitor` を起動する。Dot・Duet・Muse の接続状態にかかわらず、リソースの観測を続ける。書類フォルダへのアクセス確認で処理が止まらないよう、監視本体と `qt-muse` は Nix のパッケージを使う。`qt-muse` だけを更新するには `flake.nix` の `quartetto-muse` の `rev` を差し替えて `nix flake lock` でその入力だけの差分を確認する。Runner が SSH で呼ぶ `~/.local/bin/qt-muse` も監視と同じ実行ファイルへのリンクにする。通常ファイルは上書きしない。Chrome のプロファイルはログインユーザーのものを参照する。接続には `connection.json` の `hub` の端末鍵を使う。ログは `~/Library/Logs/quartetto-monitor.log`。`./quartetto start monitor` は併用しない。
- `github-runner-priority-server.nix` は、OS を問わない Unity の CI (`runs-on: [self-hosted, unity]`) を w1 に先に回す。GitHub Actions にランナーの優先順位が無いため、w1 に空きがある間は m1 のランナーから `unity` の印を外し、w1 が埋まるか止まるかしたら付け直す。m1 でしか動かない CI は `[self-hosted, macos, apple-silicon]` で指定し、この切り替えの影響を受けない。ログは `~/Library/Logs/github-runner-priority.log`。
- `quartetto-relay-client.nix` は server の SSH 設定から `~/.ssh/quartetto/config` を読み、`~/.local/bin/qt-relay` で他の端末への中継を利用できるようにする。
