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
- `homebrew-cli-fixed-path.nix`: Homebrew の CLI の一覧を受け取り、本体を版を含まない決まったパス (`~/.local/libexec/claude-code/claude`、`~/.local/libexec/antigravity-cli/antigravity`) に写す LaunchAgent を CLI ごとに置く（game・server）。書類フォルダの許可 (TCC) は CLI の実行パスごとに付くため、版ごとのパス (`Caskroom/<cask>/<版>/…`) から動かすと版が上がるたびに聞き直される。起動時と Homebrew の差し替え時に写し直し、入っていない CLI は写さずにログへ 1 行書いて終わる。ログは `~/Library/Logs/<CLI 名>-fixed-path.log`
- `tailscale.nix`: nixpkgs の tailscaled を launchd で常駐させる（game・server）。GUI 版は sandbox 制約で Tailscale SSH を受けられないため、この 2 台は cask の tailscale-app を入れない
- `quartetto-relay.nix` は game と server の SSH 中継を常駐させる。`qt-connection join <招待ファイル>` でホストごとに `relay` と `hub` の鍵を登録する。中継は `~/.config/quartetto/connection.json` の `relay` を使い、登録状態は `qt-connection check relay` で確かめる。
- `quartetto-runner.nix` は game のログインユーザーで `qt-runner --managed` を常駐させる。実行許可と作業先は Console の「リソース」で管理し、Runner が自身の権限で使える作業コピーを報告する。CLI はこの Mac で起動し、Muse の操作だけを指定した接続先で実行する。Runner が再起動しても実行中の Worker は終了させない。ログは `~/Library/Logs/quartetto-runner.log`。
- server と Windows の WSL では Quartetto の端末用インストーラーで Runner を管理する。中継は引き続きシステム側で管理する。同じ端末で Runner を二重に自動起動しない。
- `quartetto-monitor.nix` は server のログイン時に `qt-monitor` を起動する。Conductor の会話を停止しても、監視と Console の現状確認は続く。書類フォルダへのアクセス確認で処理が止まらないよう、監視本体と `qt-muse` は Nix のパッケージを使う。`qt-muse` だけを更新するには `flake.nix` の `quartetto-muse` の `rev` を差し替えて `nix flake lock` でその入力だけの差分を確認する。Runner が SSH で呼ぶ `~/.local/bin/qt-muse` も監視と同じ実行ファイルへのリンクにする。通常ファイルは上書きしない。Chrome のプロファイルはログインユーザーのものを参照する。接続には `connection.json` の `hub` の端末鍵を使う。ログは `~/Library/Logs/quartetto-monitor.log`。`./quartetto start monitor` は併用しない。
- `quartetto-conductor.nix`: quartetto の Conductor を常駐させる LaunchAgent（server のみ）。SSH と LaunchAgent で書類フォルダの許可を必要としない `~/src/quartetto` を作業場所にする。再開情報は `~/.claude/projects/` にある作業場所ごとのディレクトリから読む。クラウドのセッションにはバイパスのモードがないため、ここで `claude remote-control --permission-mode bypassPermissions --name Conductor` を動かす。`io.quartetto.apply-nix` が動いている間は、nix-darwin の再登録と競合しないように見張りによる起動を待つ。起動前に Hub 用の鍵とクローンを待ち、フォルダの信頼を `~/.claude.json` に書く。Hub への認証には端末専用の `~/.config/quartetto/keys/hub`（`QT_HUB_TOKEN_FILE`）を使う。claude は `homebrew-cli-fixed-path.nix` が置く `~/.local/libexec/claude-code/claude` から動かし、そこが差し替わったら起動し直す。ログは `~/Library/Logs/quartetto-conductor.log`
  - 見張り（`quartetto-conductor-watch`）は 1 分おきに Conductor を確かめ、止まりが続けば 30 分おきに起動し直しを試し続ける（「戻りません」の知らせは止まり 1 回につき 1 度だけ）。remote-control が居て本体が居ない復活待ちでは、起動し直しから 20 分は起動し直さず、次の起動し直しの時刻と新しいセッションへの切り替えの予告を知らせる。本体や claude-watch が launchd から外れていれば `~/Library/LaunchAgents` の plist から読み込み直す。Conductor が起動し直しを予約した場合は、予約の後のターン終わりでも起動し直し、予約を消す（予約が期限切れの場合や別の経路で起動し直された場合は、起動し直さずに予約を消す）。振る舞いは `nix-darwin/tests/quartetto-conductor-watch-test.sh` で確かめる
  - つなぎ直しの失敗は、試みの後に `bridge-pointer.json` の `environmentRevivedAt` が進んだかで数える。復活しなかった試みが 2 回続いたら（すぐ落ちたものと 15 分以上居座ったものだけ数え、5〜15 分で殺されたものは数えない）記録を退避して新しいセッションで起動し、見張りが Console に知らせる。数え方は `nix-darwin/tests/quartetto-conductor-resume-test.sh` で確かめる
