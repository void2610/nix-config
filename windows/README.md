# Windows 機 (w1)

Windows デスクトップ 1 台を、Quartetto のワーカーと GitHub Actions の Unity 用ランナーを兼ねる常駐機として使うための設定。

| 層 | 実体 | 宣言の置き場 |
|---|---|---|
| Windows 本体 | Unity Editor・Hub・ダイアログ番人・CI ランナー・Tailscale | `windows/host.psd1` と `apply-admin.ps1` / `apply-user.ps1` |
| WSL2 (NixOS-WSL) | Worker (claude)・uloop / unity-open / liminal / powershell.exe (Windows 側を interop で起動)・git・sshd | `nixos/` と `home-linux/profiles/wsl.nix` (`.#wsl`) |

Nix は Windows 本体を管理できないため、Windows 側は `host.psd1` に値を集め、スクリプトを何度流しても同じ状態に収束するよう冪等に書いている。

## 置き場の方針

- C: は SSD (500GB)、D: は HDD (2TB)。Unity の Library と nix store は I/O が多いので、すべて C: に置く
- Unity Editor は `C:\Unity\Editors`。Program Files に置くと、版を足すたびに UAC が出るため使わない
- Unity Hub 4 は MSIX で、headless のコマンドが単体の Unity CLI (`unity`、winget の `Unity.CLI`) に移った。Editor の導入はこちらで行う
- Unity プロジェクトは Windows 側の NTFS (`C:\Users\izumi\Documents\GitHub\<repo>`) に置く。WSL 側に置くと Editor のファイル監視が効かない
- ランナーは 3 つ (`w1`、`w1-2`、`w1-3`)。置き場は `C:\actions-runner`、`C:\actions-runner-2`、`C:\actions-runner-3`、作業領域はそれぞれの下の `_work`。Library が残るので、2 回目以降のテストは再インポートなしで速い
- 予定のタスクと WSL の `unity-open` が読むスクリプトは `%USERPROFILE%\.local\share\winhost`。`apply-user.ps1` が clone の `windows/` から写す (`lib.ps1`・`host.psd1`・`dialog-rules.psd1`・`unity-open.ps1`・`tasks\*.ps1`)。clone を直接読ませると、Worker の開始や後片付けが clone の枝を切り替えたときにスクリプトが消え、次のログオンからタスクが動かなくなるため。`windows/` を直したら `apply-user.ps1` を流し直す
- liminal-cli の Windows 版 (`C:\Unity\liminal\liminal.exe`、host.psd1 の `Liminal`) も uloop と同じく固定パスに置き、WSL から interop で起こす
- Windows 版の Node (`C:\Unity\node`、host.psd1 の `Node`) は公式の zip を利用ユーザーの権限で置く。uloop V2 のプロジェクト (uLoopMCP 2.x) では、uloop の dispatcher が Windows 側の `npm.cmd` で uloop-cli を起こすため要る
- ログと状態は `%USERPROFILE%\.local\state\winhost`。AppData に置くと、パッケージ化されたアプリ (Claude デスクトップ) からは書き込みが仮想化され、タスクが書いた実ファイルと別物に見える

## 適用

```powershell
# 管理者が要るもの (UAC の確認が 1 回出る): 電源・Windows Update・winget・コンピューター名・WSL・Hyper-V ファイアウォール・OpenSSH Server
pwsh -File windows\apply-admin.ps1
# OpenSSH Server だけを入れ直すとき (apply-admin.ps1 から呼ばれるものと同じ。wsl --update を流さないので WSL を止めない)
pwsh -File windows\apply-openssh.ps1
# 利用ユーザーのまま流すもの: .wslconfig・ランナー本体・Unity Editor・NixOS-WSL の登録と nixos-rebuild・ログオン時タスク
pwsh -File windows\apply-user.ps1
# ランナーの組織への登録 (一度だけ。gh に admin:org 付きでログイン済みであること)
pwsh -File windows\register-runner.ps1
```

OpenSSH Server の機能は、保留中の更新と重なると `Staged` で止まり、再起動するまで `sshd` のサービスが作られない (w1 の初回で実際に起きた)。そのとき `apply-openssh.ps1` は再起動待ちの印を残して 3010 で終わるので、再起動してからもう一度流す (UAC の「はい」がもう 1 回要る)。

`apply-user.ps1` は最後に、まだ揃っていないもの (再起動待ち・人の操作待ち) を `PENDING:` として出す。

WSL の機能の有効化と Windows Update の累積更新が重なると、記録上は「有効」なのに本体 (`vmcompute` サービス) が入らず、`wsl --status` が「仮想化が有効になっていない」と言い続けることがある (w1 で実際に起きた)。その場合は次を流す。機能を無効 → 再起動 → SYSTEM のタスクで有効 → 再起動、と自動で進む。

```powershell
pwsh -File windows\repair-vm-platform.ps1
```

リポジトリは `.gitattributes` で全ファイル LF に固定している。WSL の NixOS は Windows 側の clone を `/mnt/c` 経由で flake として読むため、CRLF で取り出されると `.nix` 内のシェル断片に `\r` が混じってビルドが落ちる。

WSL の NixOS は、2 回目以降は WSL の中からでも反映できる。

```bash
sudo nixos-rebuild switch --flake /mnt/c/Users/<Windows のユーザー名>/Documents/GitHub/nix-config#wsl
```

## WSL から Unity を扱う

Worker (WSL の claude) は、次の命令だけで Windows 側の Editor を開いて操作する。どれも `home-linux/profiles/wsl.nix` で宣言している。

```bash
cd /mnt/c/Users/izumi/Documents/GitHub/<repo>
unity-open                 # このプロジェクトを Windows 側の Editor で開く (開いていれば何もしない)
uloop compile              # uloop で Editor を操作する (get-logs・run-tests など)
liminal health             # LiminalPalette の CLI で Editor を操作する
liminal test editmode
powershell.exe -NoProfile -Command '...'   # Windows の PowerShell (pwsh.exe は PowerShell 7)
```

- `unity-open` は Editor を `Start-Process` ではなく CreateProcess で起こす (`lib.ps1` の `Start-UnityEditor`)。Unity CLI (MSIX) が `HKCU\...\App Paths\unity.exe` に `Path` を登録しているため、ShellExecute (`Start-Process`) で `Unity.exe` を起こすと、Editor の環境に既存の `Path` とは別に `PATH` (Unity CLI の置き場だけ) が足される。UPM (Node) はそちらを読むので `No 'git' executable was found` になり、git のパッケージが解決できない。常駐タスクの `tasks/unity-editor.ps1` も同じ起こし方にしている
- `uloop` は `C:\Unity\uloop\uloop.exe` を起こす包み。WSL の interop は WSL の起動時の Windows の環境しか引き継がないので、Node を足した Windows の `Path` を `WSLENV` で渡している
- `liminal` は `C:\Unity\liminal\liminal.exe` (liminal-cli の Windows 版、host.psd1 の `Liminal`) を起こす包み。Windows 版なので cwd・トークン (`%USERPROFILE%\.liminal-palette\token`)・Editor の projectPath がそのまま合い、`--port` や `LP_TOKEN` を手で渡さなくてよい。パッケージ同梱の Python 版は liminal-palette 0.4.0 で消えている
- WSL は Windows の PATH を引き継がない (`nixos/modules/base.nix`) ので、`powershell.exe` と `pwsh.exe` だけは名前を変えずに包んでいる

## ログオン時に起動するタスク

GUI が要るものはサービス (Session 0) では動かないので、すべて利用ユーザーの対話セッションでログオン時に起動する。スクリプトは clone ではなく `%USERPROFILE%\.local\share\winhost\tasks` の写しを読む。`conhost --headless` で窓を出さず、落ちたら 1 分おきに起こし直す。

| タスク | スクリプト | 役割 |
|---|---|---|
| `winhost-wsl-keepalive` | `tasks/wsl-keepalive.ps1` | WSL を起こし続ける。止まると Quartetto の SSH 中継 が届かない |
| `winhost-unity-editor` | `tasks/unity-editor.ps1` | Editor をプロジェクトを開いた状態で常駐させ、落ちたら開き直す |
| `winhost-dialog-watcher` | `tasks/dialog-watcher.ps1` | Unity / Hub の確認ダイアログを `dialog-rules.psd1` に従って閉じる |
| `winhost-actions-runner` | `tasks/actions-runner.ps1` | ランナーごとに子を起こして `run.cmd` を同時に回す。Editor より後に起こし、Licensing Client を先に立てさせる |

Editor を手で止めておきたいときは `%USERPROFILE%\.local\state\winhost\unity-editor.disabled` を置く。

## ネットワーク

- `.wslconfig` は `networkingMode=mirrored`。WSL から Windows 側の `localhost:<ポート>` (MCP など) にそのまま届く
- uloop だけは例外で、Editor 側が本人だけが開ける Windows の名前付きパイプで待ち受けるため、Linux 版の uloop からは届かない。`apply-user.ps1` が Windows 版を `C:\Unity\uloop\uloop.exe` に置き、WSL の `uloop` はそれを interop で起動する薄い包みにしている。Unity プロジェクト (`/mnt/c/...`) の中で `uloop status` を叩けば Editor に届く
- mirrored では Windows とポートを共有するので、WSL の sshd は 2222 番 (Windows の OpenSSH と衝突させない)
- mirrored では WSL への外からの接続が Hyper-V ファイアウォールで既定で遮断されるため、`apply-admin.ps1` が 2222 番だけ開ける
- 外からは Tailscale (Windows 側) 経由で `ssh -p 2222 shuya@w1` で入る
- Windows 本体にも OpenSSH Server (22 番、`apply-openssh.ps1`、host.psd1 の `OpenSsh`) を立てている。UAC の「はい」はセキュアデスクトップに出て遠隔からは押せないが、管理者の利用者 (izumi) に鍵で入ったセッションは最初から昇格している (`whoami /groups` に High Mandatory Level) ので、管理者の作業はここから流す。m1 からは `ssh w1-win` (`nix-darwin/modules/w1-win-ssh.nix`)。鍵は WSL の sshd と同じもの、Hub の証明書 (principal `shuya`) も `administrators_authorized_keys` の `cert-authority` の行で受け入れる。パスワードでは入れず、ファイアウォールは Tailscale のアドレス (100.64.0.0/10) からだけ開ける。既定のシェルは PowerShell 7
- mirrored は既定で Windows 自身から自分の LAN / Tailscale アドレスへの折り返しを通さないので、`.wslconfig` の `hostAddressLoopback=true` で許している (w1 の上で `Test-NetConnection w1 -Port 2222` で確かめられる)
- `vmIdleTimeout=-1` と keepalive タスクで、WSL が放置で止まらないようにしている

## CI

`ci/unity-editmode.example.yml` を対象リポジトリの `.github/workflows` に写して使う。要点は次のとおり。

- Unity.exe は GUI アプリなので、pwsh の `&` では終了を待たない。`Start-Process -PassThru` で起動して `WaitForExit()` で待つ
- `-Wait` は Unity が起こす Licensing Client の終了まで待って止まるので使わない。`-NoNewWindow` も標準入出力のハンドルが引き継がれてステップが終わらなくなるので付けない
- Windows では `-logFile -` で標準出力に出せないので、ファイルに書いてから表示する
- game-ci の公式アクションは Linux コンテナ前提なので使えない

Unity のテストは `runs-on: [self-hosted, unity]` で選ぶ。w1 に空きがあれば w1、無ければ m1 で動く (`nix-darwin/modules/github-runner-priority-server.nix`)。WebGL のビルドは、モジュールの入っている m1 だけで動かす。

ランナーは組織 (`void2610-org`) スコープで、Mac のランナーと同じ Default グループに登録する。Default グループは public リポジトリ (void-red) にも開いたままにしている (2026-12-03 に判断)。そのため public リポジトリの fork PR が workflow を書き換えて `runs-on: self-hosted` を指定すると、任意のコードがこの機械で走りうる。外部からの PR を受けるようになったら、Runner groups の「Allow public repositories」を切るか、fork PR の workflow 実行に承認を必須にする。

## RAM

16GB を Unity Editor (常駐)、CI の Unity (バッチ)、WSL で分け合う。WSL は `.wslconfig` で 6GB に制限している。CI の Unity は 1 つで約 3GB を使うので、ランナーは 3 つにしている (4 つ目を動かすと、全部のテストが約 2 倍の時間になる)。CI と Worker が同時に重い処理をすると足りなくなりうるので、詰まるようなら WSL の上限か、ランナーの同時実行を見直す。

## 人の操作が要るもの

自動化できない、またはアカウントの操作になるものだけ。

1. `apply-admin.ps1` の UAC 確認で「はい」を押す。OpenSSH Server が入った後は、管理者の作業は m1 から `ssh w1-win` で流せるので、ここで押すのは最初の 1 回だけでよい
2. Autologon (`autologon` コマンド) で Windows のパスワードを入れ、自動ログインを有効にする。再起動後に無人でデスクトップが立つことが、Editor 常駐とランナーの前提。Microsoft アカウントなら Username はメールアドレス、Domain はコンピューター名。「Windows Hello サインインのみを許可する」が有効だとパスワードが違うと言われるので、先に切り、一度パスワードでサインインし直しておく
3. 再起動する (WSL の有効化とコンピューター名の変更の反映)
4. Tailscale にログインする。設定で「Run unattended」を有効にし、ログイン前から tailnet につながるようにする
5. Windows 側の gh にログインする: `gh auth login -s admin:org` と `gh auth setup-git`。非公開リポジトリの clone とランナー登録トークンの発行に使う
6. パスワードマネージャーの `nix-config sops age key` を `%USERPROFILE%\.config\sops\age\keys.txt` に置く。WSL の NixOS が GitHub の SSH 鍵を復号するのに使う
7. Unity アカウントにサインインし (`unity auth login` でブラウザが開く)、ライセンスと規約に同意する。同意の後は `unity terms accept --yes` と `unity license activate --personal --accept-eula` で済む。ライセンスが無いと Editor は「License error」で止まるので、それまでは `unity-editor.disabled` を置いて常駐を止めておく
8. WSL の中で `claude auth login` を流し、開いたブラウザで承認してコードを貼る

## ダイアログ番人の規則を足す

規則に当たらなかったダイアログは `%USERPROFILE%\.local\state\winhost\logs\dialog-watcher.log` に、タイトル・本文・ボタン名が `unmatched` として 1 回だけ記録される。実物の文言を見て `dialog-rules.psd1` に規則を足す。Unity ID のサインインや二要素認証は自動化の対象外。
