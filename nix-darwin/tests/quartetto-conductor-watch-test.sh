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
  print)
    grep -qx "${2##*/}" "$QT_TEST_DIR/loaded" || exit 1
    # 本体の pid は、pid ファイルがある場面だけ返す
    if [ "${2##*/}" = org.nixos.quartetto-conductor ] && [ -f "$QT_TEST_DIR/pid" ]; then
      echo "pid = $(cat "$QT_TEST_DIR/pid")"
    fi ;;
  bootstrap) label=$(basename "$3" .plist); echo "$label" >> "$QT_TEST_DIR/loaded" ;;
  kickstart) : ;;
esac
STUB
# 本体・remote-control の有無と起動からの時間を、ファイルと時刻の差し替えで作る
cat > "$work/ps" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"-axo"*)
    if [ -f "$QT_TEST_DIR/body" ]; then echo "200 $(cat "$QT_TEST_DIR/pid") claude --sdk-url dummy"; fi ;;
  *"state="*)
    echo "$(cat "$QT_TEST_DIR/pid") 1 20:00 S claude remote-control --session-id dummy-session-id-1234567890" ;;
  *"etime="*)
    age=$((QT_CW_NOW - QT_TEST_BOOT))
    printf '%02d:%02d:%02d\n' $((age / 3600)) $(((age % 3600) / 60)) $((age % 60)) ;;
  *"command="*)
    if [ -f "$QT_TEST_DIR/rc" ]; then echo "claude remote-control --session-id dummy"; else echo "/bin/bash start.sh"; fi ;;
esac
STUB
# Hub の代わり。知らせの送信先と本文を curl-calls に残し、会話は空で返す
cat > "$work/curl" <<'STUB'
#!/usr/bin/env bash
cat > /dev/null
echo "$*" >> "$QT_TEST_DIR/curl-calls"
for a in "$@"; do url=$a; done
case $url in
  */v1/console/conversation) echo '{"conductor":{"heartbeat_at":null,"usage_limit_until":null},"items":[]}' ;;
  *pending=1) echo '{"items":[]}' ;;
  */v1/console/replies) : ;;
esac
STUB
chmod +x "$work/launchctl" "$work/ps" "$work/curl"
# TCC の確認は無い場面だけを見るため、実機のログを読ませない
: > "$work/tcc-empty"

fail=0
check() { if eval "$2"; then echo "OK: $1"; else echo "NG: $1"; fail=1; fi; }

# 0 分目から minutes 分目まで 1 分おきに見張りを走らせる
run_minutes() {
  local start=$1 minutes=$2 m
  for ((m = 0; m <= minutes; m++)); do
    : > "$work/calls"
    QT_TEST_DIR=$work QT_CW_NOW=$((start + m * 60)) QT_CW_STATE="$work/state" \
      QT_CW_LAUNCHCTL="$work/launchctl" QT_CW_PS="$work/ps" QT_CW_TAKEOVER=false \
      QT_CW_HUB_URL="${hub_url:-}" QT_CW_TOKEN_FILE="${token_file:-}" QT_CW_HOST=m1 QT_CW_AGENTS_DIR="$work/agents" \
      QT_CW_CURL="$work/curl" QT_CW_BRIDGE_POINTER="$work/pointer" QT_CW_SWITCH_MARKER="$work/marker" \
      QT_CW_TCC_FIXTURE="$work/tcc-empty" \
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

echo "== 3. remote-control が居て本体が居ない復活待ちが続く =="
printf 'org.nixos.quartetto-conductor\norg.nixos.quartetto-conductor-claude-watch\n' > "$work/loaded"
echo 100 > "$work/pid"; : > "$work/rc"; rm -f "$work/body" "$work/marker" "$work/state"
printf '{"sessionId":"dummy-session-id-1234567890","environmentId":"dummy-environment-1234567890","pid":100,"environmentRevivedAt":1764999000000}' > "$work/pointer"
: > "$work/out"; : > "$work/timeline"
export QT_TEST_BOOT=$start
run_minutes "$start" 55
cat "$work/timeline"
grep '知らせ' "$work/out" | sed 's/^/  log: /'
check "起動し直しから 20 分は起動し直さず、20 分と 50 分に起動し直す" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '20分: 50分: ' ]"
check "復活待ちの知らせは 1 回だけで、次の起動し直しの時刻と切り替えの予告がある" \
  "[ \$(grep -c '知らせ: Conductor が復活待ちです' '$work/out') -eq 1 ] && grep -q \"次に起動し直すのは \$(/bin/date -r $((start + 1200)) '+%H:%M') で、それでも戻らなければ新しいセッションに切り替えます\" '$work/out'"
check "「起動し直しても戻りません」は出さない" \
  "! grep -q '知らせ: 起動し直しても戻りません' '$work/out'"
check "止まりの疑いは復活待ちとして記録し、remote-control が居ないとは言わない" \
  "grep -q '止まりの疑い (復活待ち' '$work/out' && ! grep -q 'remote-control が居ない' '$work/out'"
check "20 分過ぎたらプロセスと bridge-pointer を伏せて 1 回だけログに残す" \
  "[ \$(grep -c 'bridge-pointer.json:' '$work/out') -eq 1 ] && grep 'bridge-pointer.json:' '$work/out' | grep -q 'environmentRevivedAt' && ! grep -q 'dummy-session-id-1234567890' '$work/out' && ! grep -q 'dummy-environment-1234567890' '$work/out'"

echo "== 4. 新しいセッションへの切り替えの印がある =="
rm -f "$work/pid" "$work/rc" "$work/body" "$work/state"
echo "$start" > "$work/marker"
echo dummy > "$work/token"
: > "$work/out"; : > "$work/timeline"; : > "$work/curl-calls"
hub_url=http://hub.invalid token_file="$work/token" run_minutes "$start" 2
grep '知らせ' "$work/out" | sed 's/^/  log: /'
check "切り替えと理由を Hub へ 1 回だけ知らせ、印を消す" \
  "[ ! -e '$work/marker' ] && [ \$(grep -c 'v1/console/replies' '$work/curl-calls') -eq 1 ] && grep -q '新しいセッションに切り替えました' '$work/curl-calls' && grep -q 'つなぎ直しが 2 回続けて環境の復活に至らなかったため' '$work/curl-calls'"

exit "$fail"
