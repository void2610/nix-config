# Windows のランナーに空きがあれば macOS のランナーから unity の印を外し、無ければ付ける。
url=https://api.github.com/orgs/void2610-org/actions/runners

# トークンがプロセスの一覧に出ないよう、引数ではなくファイルとして渡す
github() {
  curl -fsS --max-time 15 -H @<(printf 'Authorization: Bearer %s\n' "$(cat "$TOKEN_FILE")") \
    -H 'Accept: application/vnd.github+json' "$@"
}

runners=$(github "$url?per_page=100")
open=$(jq '[.runners[] | select(.os == "Windows" and .status == "online" and (.busy | not)
  and any(.labels[]; .name == "unity"))] | length' <<<"$runners")
take=false
if [ "$open" -eq 0 ]; then take=true; fi

jq -r --argjson take "$take" '.runners[] | select(.os == "macOS")
  | select(any(.labels[]; .name == "unity") != $take) | "\(.id) \(.name)"' <<<"$runners" |
  while read -r id name; do
    if "$take"; then
      github -X POST -d '{"labels":["unity"]}' "$url/$id/labels" >/dev/null
      echo "$(date '+%m/%d %H:%M:%S') w1 に空きが無いため、${name} で Unity の CI を引き受ける"
    else
      github -X DELETE "$url/$id/labels/unity" >/dev/null
      echo "$(date '+%m/%d %H:%M:%S') w1 の空き ${open}、${name} は Unity の CI を引き受けない"
    fi
  done
