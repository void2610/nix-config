#!/usr/bin/env bash
# quartetto-conductor.nix のつなぎ直しの失敗の数え方を、時刻と記録の場所を差し替えて実機の Conductor に触らずに確かめる。
set -euo pipefail

repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
attr="$repo#darwinConfigurations.server.config.launchd.user.agents.quartetto-conductor.serviceConfig.ProgramArguments"
# 描画済みの起動スクリプトはストアのパスとして得られるため、その derivation を作ってから使う
drv=$(nix eval --raw "$attr" --apply 'a: builtins.head (builtins.attrNames (builtins.getContext (builtins.elemAt a 1)))')
start_script=$(nix build --no-link --print-out-paths "$drv^out")
# 判定のスクリプトは起動スクリプトの中のストアのパスから取る
script=$(grep -o '/nix/store/[^ ]*-quartetto-conductor-resume-check\.sh' "$start_script" | head -n 1)

work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT

# 実際の起動場所と履歴のパスがずれると再接続できない。
checkout=$(sed -n 's/^ *cd \(.*\) || exit 1$/\1/p' "$start_script")
[[ $checkout == /Users/*/src/quartetto ]]
grep -Fq "/.claude/projects/${checkout//\//-}/bridge-pointer.json" "$script"

# 前の remote-control が動いている場面を作るため、ps は印ファイルがあるときだけ返す
cat > "$work/ps" <<'STUB'
#!/usr/bin/env bash
if [ -f "$QT_TEST_DIR/prev-running" ]; then echo "claude remote-control --session-id dummy"; fi
STUB
chmod +x "$work/ps"

fail=0
check() { if eval "$2"; then echo "OK: $1"; else echo "NG: $1"; fail=1; fi; }

# 記録を置き直して、場面の最初から数え直せるようにする
reset_case() {
  rm -f "$work/state" "$work/marker" "$work/prev-running" "$work"/pointer.bak-*
  printf '{"sessionId":"dummy-session","pid":999999,"environmentRevivedAt":%s}' "${1:-1000}" > "$work/pointer"
}

# 時刻 now で判定を 1 回走らせ、標準出力と終了コードを out と rc に残す
attempt() {
  rc=0
  out=$(QT_TEST_DIR=$work QT_RC_POINTER="$work/pointer" QT_RC_STATE="$work/state" \
    QT_RC_MARKER="$work/marker" QT_RC_NOW="$1" QT_RC_PS="$work/ps" \
    /bin/bash "$script") || rc=$?
}

start=1765000000

echo "== 1. 居座り (15 分以上復活しない) が 2 回続く =="
reset_case
attempt "$start"
check "1 回目の試みはつなぎ直す" "[ '$out' = dummy-session ] && [ $rc -eq 0 ]"
attempt $((start + 1800))
check "居座り 1 回ではまだ切り替えない" "[ '$out' = dummy-session ] && [ ! -e '$work/marker' ]"
attempt $((start + 3600))
check "居座り 2 回で新しいセッションへ切り替える" \
  "[ '$out' = new ] && [ -e '$work/marker' ] && [ ! -e '$work/pointer' ] && ls '$work'/pointer.bak-* >/dev/null && [ ! -e '$work/state' ]"

echo "== 2. 5 分以内に落ちる試みが 2 回続く =="
reset_case
attempt "$start"
attempt $((start + 120))
check "落ちた 1 回ではまだ切り替えない" "[ '$out' = dummy-session ] && [ ! -e '$work/marker' ]"
attempt $((start + 240))
check "落ちた 2 回で新しいセッションへ切り替える" "[ '$out' = new ] && [ -e '$work/marker' ]"

echo "== 3. 復活した試みは数えず、数を 0 に戻す =="
reset_case 1000
attempt "$start"
attempt $((start + 1800))
check "居座り 1 回を数える" "[ \"\$(awk '{print \$2}' '$work/state')\" = 1 ]"
printf '{"sessionId":"dummy-session","pid":999999,"environmentRevivedAt":2000}' > "$work/pointer"
attempt $((start + 3600))
check "復活していれば数を 0 に戻してつなぎ直す" \
  "[ '$out' = dummy-session ] && [ \"\$(awk '{print \$2}' '$work/state')\" = 0 ] && [ ! -e '$work/marker' ]"
attempt $((start + 5400))
check "復活の後の居座りは 1 回目として数える" \
  "[ '$out' = dummy-session ] && [ \"\$(awk '{print \$2}' '$work/state')\" = 1 ] && [ ! -e '$work/marker' ]"

echo "== 4. 5〜15 分で殺された試みは数えない =="
reset_case
attempt "$start"
attempt $((start + 600))
attempt $((start + 1200))
check "10 分で殺された試みが続いても切り替えない" \
  "[ '$out' = dummy-session ] && [ \"\$(awk '{print \$2}' '$work/state')\" = 0 ] && [ ! -e '$work/marker' ]"

echo "== 5. 前の remote-control がまだ動いている =="
reset_case
attempt "$start"
: > "$work/prev-running"
attempt $((start + 1800))
check "判定を進めずに待つ (終了コード 3、記録はそのまま)" \
  "[ $rc -eq 3 ] && [ -z '$out' ] && [ \"\$(awk '{print \$3}' '$work/state')\" = $start ]"

echo "== 6. 記録が無い =="
reset_case
rm -f "$work/pointer"
attempt "$start"
check "新しいセッションで起動する (空の出力)" "[ -z '$out' ] && [ $rc -eq 0 ] && [ ! -e '$work/marker' ]"

exit "$fail"
