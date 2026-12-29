# nix-darwin/

macOS のシステム設定層。

- `hosts/`: ホスト固有の値（ホスト名・ユーザー名）
- `mk-configurations.nix`: nix-darwin / home-manager を束ねて flake 用の `darwinConfigurations` を構築
- `modules/`: 全ホスト共通のシステムモジュール（Homebrew・セキュリティ・macOS デフォルト等）

ホスト定義は `hosts/default.nix` に集約し、`profile` も含めて一元管理する。
各ホストは `base.nix` と `homebrew.nix` をインポートするだけで共通設定が全て入る構造。
プロジェクト固有の依存は `modules/<project>/` として分離している。

## m1server のフタを閉じたまま運用する

`server` は AC・バッテリーともスリープを禁止する常設機。放熱できる場所で給電し、移動時にはシャットダウンする。
`sleep 0` はアイドル時間の指定なので、外部画面が外れたときの `Clamshell Sleep` は別に防ぐ必要がある。

2026-12-29 はログイン時に Amphetamine の Power Protect が解除と有効化を続けて要求し、その直後に電源設定が変更された。設定を最後に変更したプロセスは特定できていない。閉じたまま一時復帰しても約45秒で `Maintenance Sleep` に戻っていた。

[電源設定](modules/power-server.nix) は Nix の適用時に加え、起動時、電源設定ファイルの変更時、15秒ごとにシステム側で確認する。設定値かカーネルの状態が戻った場合に限って `pmset -a disablesleep 1` を実行する。GUI アプリの起動順には依存しない。

```sh
pmset -g | grep SleepDisabled
ioreg -r -c IOPMrootDomain -d 1 | grep -E '"(SleepDisabled|AppleClamshellState)"'
launchctl print system/org.nixos.server-prevent-sleep | grep -E 'runs =|last exit code|run interval'
pmset -g log | grep -E 'Entering Sleep state|DarkWake from' | tail -10
```

正常時は `pmset` が `1`、カーネルの `SleepDisabled` が `Yes`。フタを閉じると `AppleClamshellState` も `Yes` になる。検査ごとに終了するため、launchd の待機中は `not running` と表示される。実行回数が増え、直近の終了コードが 0 かを確認する。

リポジトリのルートで `nix-darwin/tests/power-server-test.sh` を実行すると、実機を眠らせずに設定の上書きと復旧失敗を再現できる。
