# CLAUDE.md

## 設定の適用 (パスワード不要)

- `server` (m1server) と `game` (M5、ホスト名 Macintosh) は、パスワードなしで `sudo /run/current-system/sw/bin/darwin-rebuild switch --flake ~/nix-config#<構成名>` を実行できる。SSH 越しでもそのまま適用する。
- パスワードなしで許可しているのは darwin-rebuild だけ (`nix-darwin/modules/darwin-rebuild-sudo.nix`)。`sudo -n true` などほかのコマンドが失敗しても、rebuild できないと判断しない。
- Quartetto の qt-muse・Runner・監視の版は `flake.nix` の `quartetto-muse`・`quartetto-runner`・`quartetto` の固定で決まる。`~/.local/bin` のリンクを手で張り替えず、固定を更新して rebuild する。
- Quartetto の固定を変えた後の rebuild では、sudo の下の root が非公開の quartetto を ssh で取れず `Failed to fetch git repository` で止まる。先にユーザーのまま `nix flake archive ~/nix-config` で入力をストアへ取り込んでから rebuild する。
- Muse のブラウザは w1 で動かす (`nixos/modules/quartetto-relay.nix`)。どの端末の Runner も ssh で w1 の `~/.local/bin/qt-muse` を呼ぶため、Muse の修正は `quartetto-muse` の固定を上げて w1 を `sudo nixos-rebuild switch --flake ~/nix-config#wsl` すれば行き渡る。M1 (16GB) は CI の Unity で混むと Muse の画面が 1 分以上開かないので、操作先にしない。

## 最重要事項

- すべての設定箇所にコメントを書くこと。
- 1 つの設定ブロックを追加・変更するたびに、その直前または同じ文脈にコメントを置くこと。
- コメントは日本語で書くこと。
- コメントは「何をしているか」だけでなく、「なぜその設定が必要か」が分かる内容にすること。
- コメント不足のまま設定追加や構造変更をしないこと。

## 変更方針

- `flake.nix` は薄く保ち、構成の組み立ては `nix-darwin/` や `home-manager/` 配下に逃がす。
- ホスト固有の値は `nix-darwin/hosts/` に寄せ、profile と実ホスト名を混同しない。
- `server` 専用の設定は `work` や `game` に漏らさない。
- secrets や launchd など副作用のある設定は、適用対象ホストを明確に制限する。

## 運用メモ

- `darwin-rebuild switch --flake .` はホスト名と flake target 名が一致していないと失敗するため、通常は `.#work` や `.#server` を明示する。
- `work` 用の Melchior 環境は flake の `devShells` ではなく、`work` profile の Zsh 初期化からだけ入る。
