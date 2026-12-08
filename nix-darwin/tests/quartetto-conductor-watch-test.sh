#!/usr/bin/env bash
# quartetto-conductor.nix の見張りを、launchctl・ps・時刻を差し替えて実機の Conductor に触らずに確かめる。
set -euo pipefail

repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
attr="$repo#darwinConfigurations.server.config.launchd.user.agents.quartetto-conductor-watch.serviceConfig.ProgramArguments"
# 描画済みのスクリプトはストアのパスとして得られるため、その derivation を作ってから使う
drv=$(nix eval --raw "$attr" --apply 'a: builtins.head (builtins.attrNames (builtins.getContext (builtins.elemAt a 1)))')
script=$(nix build --no-link --print-out-paths "$drv^out")

work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
uid=$(id -u)

# launchd の代わり。読み込み済みのラベルを loaded に持ち、呼ばれた操作を calls に残す
cat > "$work/launchctl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$QT_TEST_DIR/calls"
case $1 in
  print) grep -qx "${2##*/}" "$QT_TEST_DIR/loaded" ;;
  bootstrap) label=$(basename "$3" .plist); echo "$label" >> "$QT_TEST_DIR/loaded" ;;
  kickstart) : ;;
esac
STUB
# 本体 (--sdk-url の claude) が居ない止まりを作るため、ps は何も返さない
printf '#!/bin/sh\n:\n' > "$work/ps"
chmod +x "$work/launchctl" "$work/ps"

fail=0
check() { if eval "$2"; then echo "OK: $1"; else echo "NG: $1"; fail=1; fi; }

# 0 分目から minutes 分目まで 1 分おきに見張りを走らせる
run_minutes() {
  local start=$1 minutes=$2 m
  for ((m = 0; m <= minutes; m++)); do
    : > "$work/calls"
    QT_TEST_DIR=$work QT_CW_NOW=$((start + m * 60)) QT_CW_STATE="$work/state" \
      QT_CW_LAUNCHCTL="$work/launchctl" QT_CW_PS="$work/ps" QT_CW_TAKEOVER=false \
      QT_CW_HUB_URL="" QT_CW_TOKEN_FILE="" QT_CW_HOST=m1 QT_CW_AGENTS_DIR="$work/agents" \
      /bin/bash "$script" >> "$work/out" 2>&1
    grep -E '^(bootstrap|kickstart)' "$work/calls" | sed "s/^/  ${m}分: /" >> "$work/timeline" || true
  done
}

start=1765000000

echo "== 1. 本体と claude-watch が launchd から外れている =="
: > "$work/loaded"; : > "$work/out"; : > "$work/timeline"; rm -f "$work/state"
run_minutes "$start" 6
cat "$work/timeline"
grep -E '読み込|知らせ' "$work/out" | sed 's/^/  log: /'
check "claude-watch を最初の回に読み込み直す" \
  "grep -q '0分: bootstrap gui/$uid $work/agents/org.nixos.quartetto-conductor-claude-watch.plist' '$work/timeline'"
check "本体を bootstrap してから kickstart する" \
  "grep -A1 'bootstrap gui/$uid $work/agents/org.nixos.quartetto-conductor.plist' '$work/timeline' | grep -q 'kickstart -k gui/$uid/org.nixos.quartetto-conductor'"
check "読み込み直したことを知らせる" \
  "[ \$(grep -c '知らせ: org.nixos.quartetto-conductor.* が launchd から外れていたので読み込み直しました' '$work/out') -eq 2 ]"

echo "== 2. 起動し直しても戻らない止まりが 2 時間続く =="
printf 'org.nixos.quartetto-conductor\norg.nixos.quartetto-conductor-claude-watch\n' > "$work/loaded"
: > "$work/out"; : > "$work/timeline"; rm -f "$work/state"
run_minutes "$start" 120
cat "$work/timeline"
grep '知らせ' "$work/out" | sed 's/^/  log: /'
kicks=$(grep -c 'kickstart' "$work/timeline" || true)
check "30 分おきに起動し直しを試し続ける (5・35・65・95 分の 4 回)" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '5分: 35分: 65分: 95分: ' ] && [ $kicks -eq 4 ]"
check "「起動し直しても戻りません」はこの止まりの間に 1 回だけ" \
  "[ \$(grep -c '知らせ: 起動し直しても戻りません' '$work/out') -eq 1 ]"
check "「起動し直しました」もこの止まりの間に 1 回だけ" \
  "[ \$(grep -c '知らせ: Conductor が .* から止まっていたので起動し直しました' '$work/out') -eq 1 ]"
check "読み込まれている間は bootstrap しない" "! grep -q bootstrap '$work/timeline'"

exit "$fail"
