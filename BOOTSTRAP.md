# Bootstrap

## 1. age 秘密鍵を戻す

パスワードマネージャーに保存した `nix-config sops age key` を `~/.config/sops/age/keys.txt` に復元する。

```bash
mkdir -p ~/.config/sops/age
chmod 700 ~/.config/sops/age
$EDITOR ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt
```

## 2. Nix を入れる

```bash
curl -sSfL https://artifacts.nixos.org/nix-installer | sh -s -- install
```

Nix インストール後、新しいシェルを開く。

## 3. リポジトリを clone する

```bash
git clone https://github.com/void2610/.nix-config.git ~/.nix-config
git clone https://github.com/void2610/dotfiles.git ~/dotfiles
```

## 4. nix-darwin を適用する

```bash
cd ~/.nix-config
sudo nix run nix-darwin/master#darwin-rebuild -- switch --flake .#work
```

これで `sops-nix` により SSH secrets が `~/.ssh` に復元される。
別ホストを使う場合は `.#game` / `.#work` / `.#server` に切り替える。

## 5. dotfiles をリンクする

```bash
cd ~/dotfiles
./install.sh
```

## 6. 通常の rebuild を実行する

```bash
cd ~/.nix-config
sudo darwin-rebuild switch --flake .#work
```

## 7. 動作確認

```bash
which brew
which mas
which node
which dotnet
git config user.email
ls -la ~/.ssh
```

## 8. 手動復元

- `~/dotfiles/MANUAL_APPS.md` のアプリを入れる
- Unity Editor `6000.3.10f1` と必要モジュールを入れる
- 各アプリにログインする

## 補足

- 最初に必要なのは age の秘密鍵だけ
- SSH 鍵自体は `secrets/common.yaml` から復元される
- `secrets/common.yaml` を復号できなくなるので、`~/.config/sops/age/keys.txt` は必ず別保管する

## Ubuntu (aarch64-linux)

Ubuntu では standalone home-manager でユーザー環境 (CLI) のみを管理する。sops の age 鍵は不要。

### 1. Nix を入れる

```bash
curl -sSfL https://artifacts.nixos.org/nix-installer | sh -s -- install
```

Nix インストール後、新しいシェルを開く。

### 2. リポジトリを clone する

```bash
git clone https://github.com/void2610/.nix-config.git ~/.nix-config
git clone https://github.com/void2610/dotfiles.git ~/dotfiles
```

### 3. home-manager を適用する

```bash
cd ~/.nix-config
nix run home-manager/master -- switch --flake .#ubuntu -b backup
```

2 回目以降は home-manager が PATH に入るので:

```bash
home-manager switch --flake ~/.nix-config#ubuntu
```

### 4. ログインシェルを zsh にする

```bash
command -v zsh | sudo tee -a /etc/shells
chsh -s "$(command -v zsh)"
```

### 5. dotfiles をリンクする

```bash
cd ~/dotfiles
./install.sh
```

### 6. 動作確認

```bash
which eza uv yazi node
git config user.email
```

### 補足

- ユーザー名 `shuya` / ホームディレクトリ `/home/shuya` を前提にしている (`home-linux/hosts/default.nix`)

## Windows (NixOS-WSL)

Windows 機 (w1) は Windows 本体を `windows/` の PowerShell で、WSL を `nixos/` の NixOS-WSL (`.#wsl`) で管理する。
手順と人の操作が要る箇所は `windows/README.md` にまとめている。

### 1. リポジトリを clone する

```powershell
git clone https://github.com/void2610/nix-config.git $HOME\Documents\GitHub\nix-config
```

### 2. Windows 側を収束させる

```powershell
cd $HOME\Documents\GitHub\nix-config
pwsh -File windows\apply-admin.ps1   # UAC の確認が 1 回出る。終わったら再起動する
pwsh -File windows\apply-user.ps1    # 再起動後にもう一度。NixOS-WSL の登録と nixos-rebuild まで進む
```

### 3. age 秘密鍵を戻す

パスワードマネージャーの `nix-config sops age key` を `%USERPROFILE%\.config\sops\age\keys.txt` に置いてから、`apply-user.ps1` を流し直す。
WSL 内の `/var/lib/sops-nix/key.txt` へはスクリプトが写す。

### 4. ランナーを登録する

```powershell
gh auth login -s admin:org
pwsh -File windows\register-runner.ps1
```

### 補足

- WSL のユーザー名は `shuya`、ホスト名は `w1` を前提にしている (`nixos/hosts/default.nix`、`windows/host.psd1`)
- 2 回目以降の NixOS の反映は WSL の中で `sudo nixos-rebuild switch --flake ~/.nix-config#wsl` でもよい
