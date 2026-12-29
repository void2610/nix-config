# nix-darwin の server-prevent-sleep から、システムの PATH で実行する。
set -euo pipefail

# pmset の設定と実際にスリープを制御するカーネルの両方を確認する。
# AppleClamshellState はフタの開閉状態で、スリープ禁止の有無を表す値ではない。
read_state() {
  configured=$(pmset -g | awk '$1 == "SleepDisabled" { print $2 }') || return 1
  active=$(ioreg -r -c IOPMrootDomain -d 1 | awk '$1 == "\"SleepDisabled\"" { print $3 }') || return 1
}

# ファイル変更通知が自分の書き込みでも発生するので、正常時には一切書き込まない。
if ! read_state; then
  logger -t server-prevent-sleep "電源設定を取得できないため、次の検査で再試行します"
  exit 1
fi
if [[ "$configured" == 1 && "$active" == Yes ]]; then
  exit 0
fi

# -a は AC 接続でもバッテリーでもサーバーを稼働させる従来の方針。書き込んだ後に必ず読み直す。
before="pmset=${configured:-missing}, kernel=${active:-missing}"
if pmset -a disablesleep 1 && read_state && [[ "$configured" == 1 && "$active" == Yes ]]; then
  logger -t server-prevent-sleep "SleepDisabled を復旧しました ($before)"
else
  logger -t server-prevent-sleep "SleepDisabled を復旧できません ($before)"
  exit 1
fi
