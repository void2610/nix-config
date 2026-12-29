#!/usr/bin/env bash
set -euo pipefail
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

# チームのほかの Mac でフタを閉じたときまでスリープを妨げないよう、対象と起動条件を検査する。
nix eval --no-write-lock-file --json "$repo#darwinConfigurations" --apply '
  hosts:
  let
    jobs = name: (builtins.getAttr name hosts).config.launchd.daemons;
    job = (jobs "server").server-prevent-sleep;
    cfg = job.serviceConfig;
  in
    assert builtins.all (name: !(jobs name ? server-prevent-sleep)) [ "game" "work" ];
    assert cfg.RunAtLoad && cfg.StartInterval > 0 && cfg.StartInterval < 45;
    assert cfg.ThrottleInterval < cfg.StartInterval;
    assert cfg.WatchPaths == [ "/Library/Preferences/com.apple.PowerManagement.plist" ];
    assert builtins.match ".*server-prevent-sleep" job.command != null;
    true
'

# 実機を眠らせずに、ログイン時の上書きとカーネル側だけの設定ずれを再現する。
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pmset() {
  case "$*" in
    -g)
      [[ "$scenario" != read-error ]] || return 1
      [[ "$configured" != missing ]] || return 0
      printf ' SleepDisabled  %s\n' "$configured" ;;
    '-a disablesleep 1')
      echo write >> "$tmp/writes"
      [[ "$scenario" != write-error ]] || return 1
      if [[ "$scenario" != ignored ]]; then
        configured=1
        active=Yes
      fi ;;
    *) return 1 ;;
  esac
}
ioreg() { printf '    "SleepDisabled" = %s\n' "$active"; }
logger() { echo "$*" >> "$tmp/log"; }

check() {
  local scenario=$1 configured=$2 active=$3 expected=$4 writes=$5 result=0
  : > "$tmp/writes"
  : > "$tmp/log"
  # 監視スクリプトが exit するので毎回独立したシェルで実行する。
  # shellcheck source=../files/server-prevent-sleep.sh
  (source "$repo/nix-darwin/files/server-prevent-sleep.sh") || result=$?
  [[ $result == "$expected" && $(wc -l < "$tmp/writes") -eq $writes ]] || {
    echo "失敗 $scenario (終了コード $result)" >&2
    exit 1
  }
  if [[ $scenario == healthy ]]; then
    [[ ! -s "$tmp/log" ]]
  else
    [[ -s "$tmp/log" ]]
  fi
}

check healthy 1 Yes 0 0
check reset 0 No 0 1
check missing missing No 0 1
check kernel-only 1 No 0 1
check settings-only 0 Yes 0 1
check read-error 1 Yes 1 0
check write-error 0 No 1 1
check ignored 0 No 1 1
echo "server-prevent-sleep: 8 tests passed"
