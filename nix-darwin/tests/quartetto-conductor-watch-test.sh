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
    if [ "${2##*/}" = io.quartetto.apply-nix ]; then echo "pid = 300"; fi
    # 本体の pid は、pid ファイルがある場面だけ返す
    if [ "${2##*/}" = org.nixos.quartetto-conductor ] && [ -f "$QT_TEST_DIR/pid" ]; then
      echo "pid = $(cat "$QT_TEST_DIR/pid")"
    fi ;;
  bootstrap) label=$(basename "$3" .plist); echo "$label" >> "$QT_TEST_DIR/loaded" ;;
  kickstart) if [ -f "$QT_TEST_DIR/kick-fail" ]; then exit 1; fi ;;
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
  local start=$1 minutes=$2 offset=${3:-0} m
  for ((m = 0; m <= minutes; m++)); do
    : > "$work/calls"
    # macOS の Bash では UTF-8 の読点が変数名の一部と解釈されることがある
    LC_ALL=ja_JP.UTF-8 QT_TEST_DIR=$work QT_CW_NOW=$((start + m * 60)) QT_CW_STATE="$work/state" \
      QT_CW_LAUNCHCTL="$work/launchctl" QT_CW_PS="$work/ps" QT_CW_TAKEOVER=false \
      QT_CW_HUB_URL="${hub_url:-}" QT_CW_TOKEN_FILE="${token_file:-}" QT_CW_HOST=m1 QT_CW_AGENTS_DIR="$work/agents" \
      QT_CW_CURL="$work/curl" QT_CW_BRIDGE_POINTER="$work/pointer" QT_CW_SWITCH_MARKER="$work/marker" \
      QT_CW_RESTART_REQUEST="$work/restart-request.json" QT_CW_TURN_STATE="$work/turn.json" \
      QT_CW_RESTART_MAX_AGE="${restart_max_age:-86400}" \
      QT_CW_TCC_FIXTURE="$work/tcc-empty" \
      /bin/bash "$script" >> "$work/out" 2>&1
    grep -E '^(bootstrap|kickstart)' "$work/calls" | sed "s/^/  $((offset + m))分: /" >> "$work/timeline" || true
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

# 予約の場面は本体が居る正常な形から始め、印と状態を場面ごとに消す
start_ms=$((start * 1000))
reset_scene() {
  printf 'org.nixos.quartetto-conductor\norg.nixos.quartetto-conductor-claude-watch\n' > "$work/loaded"
  echo 100 > "$work/pid"; : > "$work/rc"; : > "$work/body"
  rm -f "$work/state" "$work/marker" "$work/pointer" "$work/restart-request.json" "$work/turn.json" "$work/kick-fail"
  : > "$work/out"; : > "$work/timeline"; : > "$work/curl-calls"
  hub_url="" token_file="" restart_max_age=86400
  export QT_TEST_BOOT=$start
}
write_restart_request() {
  printf '{"requested_at":%s,"reason":"%s"}\n' "$1" "$2" > "$work/restart-request.json"
}
write_turn_running() {
  printf '{"state":"running","turn_id":"turn-1","started_at":%s,"ended_at":0}\n' "$start_ms" > "$work/turn.json"
}
write_turn_ended() {
  printf '{"state":"ended","turn_id":"turn-1","started_at":%s,"ended_at":%s}\n' "$start_ms" "$1" > "$work/turn.json"
}
write_turn_ended_without_id() {
  printf '{"state":"ended","turn_id":null,"ended_at":%s}\n' "$1" > "$work/turn.json"
}

echo "== 5. 予約の後にターンが終わる =="
reset_scene
write_restart_request "$start_ms" "mod の版上げ"
write_turn_running
run_minutes "$start" 0
write_turn_ended $((start_ms + 30000))
run_minutes $((start + 60)) 2 1
cat "$work/timeline"
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "予約の後のターン終わりで次の分に 1 回だけ kickstart する" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '1分: ' ]"
check "予約が消え、理由入りの知らせが 1 回だけ出る" \
  "[ ! -e '$work/restart-request.json' ] && [ \$(grep -c '知らせ: Conductor を予約どおり起動し直しました (理由: mod の版上げ、予約:' '$work/out') -eq 1 ]"
write_restart_request 0 "取り消し"
run_minutes $((start + 240)) 0 4
check "requested_at が 0 の取り消しでは kickstart せず、印を消す" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '1分: ' ] && [ ! -e '$work/restart-request.json' ]"

echo "== 6. ターンが終わっていない、または予約より前に終わっている =="
reset_scene
write_restart_request "$start_ms" "ターンの終わり待ち"
write_turn_running
run_minutes "$start" 1
write_turn_ended $((start_ms - 1000))
run_minutes $((start + 120)) 1 2
check "running と予約より前の ended では kickstart せず、予約も残る" \
  "[ ! -s '$work/timeline' ] && [ -e '$work/restart-request.json' ]"
write_turn_ended_without_id $((start_ms + 210000))
run_minutes $((start + 240)) 0 4
check "turn_id の無い ended は起動直後の印として数えない" \
  "[ ! -s '$work/timeline' ] && [ -e '$work/restart-request.json' ]"
write_turn_ended $((start_ms + 270000))
run_minutes $((start + 300)) 2 5
cat "$work/timeline"
check "印を予約より後の ended に替えると次の分に kickstart する" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '5分: ' ] && [ ! -e '$work/restart-request.json' ]"

echo "== 7. 予約が上限より古い =="
reset_scene
restart_max_age=120
write_restart_request "$start_ms" "期限切れの確かめ"
write_turn_running
run_minutes "$start" 2
check "上限以内では予約を消さない" "[ -e '$work/restart-request.json' ]"
run_minutes $((start + 180)) 1 3
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "kickstart せず、予約を消して期限切れの知らせを 1 回出す" \
  "[ ! -s '$work/timeline' ] && [ ! -e '$work/restart-request.json' ] && [ \$(grep -c '知らせ: Conductor の起動し直しの予約が期限切れになったため.*理由: 期限切れの確かめ' '$work/out') -eq 1 ]"

echo "== 8. 予約を最初に見た後に本体 pid が変わる =="
reset_scene
write_restart_request "$start_ms" "別の経路の確かめ"
write_turn_running
run_minutes "$start" 0
echo 101 > "$work/pid"
write_turn_ended $((start_ms + 30000))
run_minutes $((start + 60)) 2 1
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "kickstart せず予約を消し、別の経路で起動し直されたことをログに残す" \
  "[ ! -s '$work/timeline' ] && [ ! -e '$work/restart-request.json' ] && grep -q '別の経路で起動し直されたものとして予約を消します' '$work/out' && ! grep -q '予約どおり起動し直しました' '$work/out'"

echo "== 9. 予約かターンの印が壊れている =="
reset_scene
printf '{壊れた' > "$work/restart-request.json"
write_turn_ended $((start_ms + 30000))
run_minutes "$start" 1
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "予約の印が壊れた JSON では kickstart せず、予約も消さず、ログに残る" \
  "[ ! -s '$work/timeline' ] && [ -e '$work/restart-request.json' ] && grep -q '起動し直しの予約の印 .*読めないか形が違う' '$work/out'"
reset_scene
write_restart_request "$start_ms" "ターンの印の確かめ"
printf 'not json' > "$work/turn.json"
run_minutes "$start" 1
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "ターンの印が壊れた JSON では kickstart せず、予約も消さず、ログに残る" \
  "[ ! -s '$work/timeline' ] && [ -e '$work/restart-request.json' ] && grep -q 'ターンの印 .*読めないか形が違う' '$work/out'"
reset_scene
printf '{"requested_at":"123","reason":"形の確かめ"}\n' > "$work/restart-request.json"
write_turn_ended $((start_ms + 30000))
run_minutes "$start" 0
check "予約の形が違うときも kickstart せず、予約も消さない" \
  "[ ! -s '$work/timeline' ] && [ -e '$work/restart-request.json' ] && grep -q '起動し直しの予約の印 .*読めないか形が違う' '$work/out'"

echo "== 10. 予約による kickstart が失敗する =="
reset_scene
write_restart_request "$start_ms" "失敗の確かめ"
write_turn_running
run_minutes "$start" 0
: > "$work/kick-fail"
write_turn_ended $((start_ms + 30000))
run_minutes $((start + 60)) 2 1
cat "$work/timeline"
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "予約が残り、知らせは 1 回だけで、次の分には再試行しない" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '1分: ' ] && [ -e '$work/restart-request.json' ] && [ \$(grep -c '知らせ: Conductor の起動し直しの予約を実行しようとしましたが、起動し直しに失敗しました' '$work/out') -eq 1 ]"
rm -f "$work/kick-fail"
run_minutes $((start + 660)) 1 11
cat "$work/timeline"
check "再試行の間隔が過ぎたら予約で起動し直して予約を消す" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '1分: 11分: ' ] && [ ! -e '$work/restart-request.json' ] && [ \$(grep -c '知らせ: Conductor の起動し直しの予約を実行しようとしましたが、起動し直しに失敗しました' '$work/out') -eq 1 ]"

echo "== 11. 止まりの判定で kickstart すると予約も消える =="
reset_scene
rm -f "$work/pid" "$work/rc" "$work/body"
write_restart_request "$start_ms" "止まりとの重なりの確かめ"
write_turn_running
run_minutes "$start" 5
cat "$work/timeline"
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "止まりの kickstart で予約が消える" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '5分: ' ] && [ ! -e '$work/restart-request.json' ] && grep -q '止まりの起動し直しで予約も消します' '$work/out'"
write_turn_ended $((start_ms + 30000))
run_minutes $((start + 360)) 4 6
check "後でターンの印を ended にしても二重に kickstart しない" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '5分: ' ]"

echo "== 12. 切り替えの知らせが出る回に本体が居ない =="
reset_scene
rm -f "$work/body"
echo "$start" > "$work/marker"
echo dummy > "$work/token"
hub_url=http://hub.invalid token_file="$work/token"
write_restart_request "$start_ms" "知らせの上書きの確かめ"
write_turn_ended $((start_ms + 30000))
run_minutes "$start" 2
grep -E '見張り|知らせ' "$work/out" | sed 's/^/  log: /'
check "切り替えの知らせが出ても、本体が居なければ予約で kickstart しない" \
  "[ ! -s '$work/timeline' ] && [ -e '$work/restart-request.json' ] && [ ! -e '$work/marker' ] && [ \$(grep -c '知らせ: Conductor が新しいセッションに切り替えました' '$work/out') -eq 1 ]"
: > "$work/body"
run_minutes $((start + 180)) 1 3
cat "$work/timeline"
check "本体が戻れば残っていた予約で kickstart する" \
  "[ \"\$(grep kickstart '$work/timeline' | awk '{print \$1}' | tr '\n' ' ')\" = '3分: ' ] && [ ! -e '$work/restart-request.json' ]"

echo "== 13. Nix の適用中に本体と監視の登録が外れる =="
reset_scene
echo io.quartetto.apply-nix > "$work/loaded"
run_minutes "$start" 6
check "Nix の適用が済むまで Conductor の起動を待つ" \
  "[ ! -s '$work/timeline' ] && grep -q 'nix-config を当てている間は動きません' '$work/out'"
: > "$work/loaded"
run_minutes $((start + 420)) 6 7
check "適用後は監視と本体の登録を復旧する" \
  "grep -q 'bootstrap .*quartetto-conductor-claude-watch.plist' '$work/timeline' && grep -q 'bootstrap .*quartetto-conductor.plist' '$work/timeline'"

exit "$fail"
