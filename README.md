# nix-config

Nix + nix-darwin + home-manager による macOS 設定管理リポジトリ。
複数ホストをプロファイルで管理する構造にしている。

## 構成

| 層 | ディレクトリ | 役割 |
|---|---|---|
| システム | `nix-darwin/` | macOS システム設定・Homebrew |
| システム | `nixos/` | Windows 機の WSL2 で動く NixOS (NixOS-WSL) |
| Windows | `windows/` | Windows 本体の宣言 (`host.psd1`) と収束スクリプト・ログオン時タスク |
| ユーザー | `home-manager/` | CLI パッケージ・シェル・dotfiles |
| 共通 | `modules/` | darwin / linux 双方から import する home-manager モジュール |
| 共通 | `pkgs/` | nixpkgs にないカスタムパッケージ |
| 秘密情報 | `secrets/` | sops-nix で暗号化した SSH 鍵等 |

## ホスト

| flake target | profile | 用途 |
|---|---|---|
| `.#game` | game | メイン機（趣味・ゲーム） |
| `.#work` | work | 会社開発機 |
| `.#server` | server | サーバーノード |
| `.#wsl` (nixosConfigurations) | wsl | Windows 機 (w1) の WSL。Quartetto のワーカー |

## 設計方針

- **ホスト**: 固有値（ホスト名・ユーザー名）のみ
- **プロファイル**: 用途別の差分
- **モジュール**: 全プロファイル共通の設定
- プロジェクト固有の依存は専用サブディレクトリで管理（例: `melchior/`）
- システム設定と ユーザー設定を nix-darwin / home-manager で明確に分離

## 日常操作

```bash
darwin-rebuild switch --flake .#work   # 設定反映
nix flake update && darwin-rebuild switch …  # パッケージ更新
darwin-rebuild --rollback                    # ロールバック
```

セットアップ手順は `BOOTSTRAP.md` を参照。

## 宣言できない Mac の設定

次の設定はシステム設定の画面で入れる。初期化した Mac では入れ直す。

- Spotlight の「検索のプライバシー」: `~/Documents/GitHub` と、game は `~/UnrealEngine-*`、server は `~/ActionsRunner`（CI の作業場所）を除外する。索引の大半をこれらのフォルダが占め、ファイルが変わるたびに CPU を使う。フォルダに置く `.metadata_never_index` は macOS 15 と 26 では効かない。隠しフォルダ（`~/.claude` など）は元から索引に入らない。
- Apple Intelligence: オフ。
- アクセシビリティの「透明度を下げる」「視差効果を減らす」: オン。`com.apple.universalaccess` への書き込みはフルディスクアクセスが要り、ssh からの rebuild が途中で止まるため、`system.defaults` には書かない。

ssh から入れるときは、`open -g` で設定画面を裏で開き、System Events で部品を 1 段ずつたどって押す（`entire contents` でまとめて読むと、負荷が高いときに応答が返らない）。前面のアプリは変わらない。フォルダの選択だけはキー入力が要るので、その間だけ設定画面を前に出す。
