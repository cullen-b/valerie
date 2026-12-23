#!/bin/sh
# Valerie, the browser on another computer of yours, through its SSH tunnel. Made by `valerie remote add`; removed by
# `valerie remote remove` there. Needs sh and curl.
key="$HOME/.valerie-remote/token"
here="http://127.0.0.1:@PORT@/mcp"

usage() {
  cat <<'END'
valerie: the browser on another computer, for agents here
  valerie open <url>                a hidden tab: prints its number and the page's controls
  valerie read [tab | url] [--focus "words"]   a page as Markdown, or just the parts about something
  valerie call <tool> [json]        one of its tools: snapshot, click, type, press_key, wait_for, screenshot, web_search, ask_user …
  valerie call --help               every tool, with what it takes
  valerie script [file]             run a script of `await tools.<name>({…})` steps (standard input without a file)
  valerie screenshot --tab N [file] save a picture of a tab
END
}

# Text as a JSON string.
quote() {
  tab=$(printf '\t')
  printf '"'
  sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$tab/\\\\t/g" | tr -d '\r' | awk '{ printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }'
  printf '"'
}

# Which agent is asking, for the question on the other computer.
who() {
  [ -n "$CLAUDECODE" ] && { echo claude-code; return; }
  p=$PPID
  for _ in 1 2 3 4 5 6; do
    [ "${p:-0}" -gt 1 ] 2>/dev/null || break
    c=$(ps -o comm= -p "$p" 2>/dev/null) || break
    c=${c##*/}
    case "$c" in claude* | codex* | opencode* | gemini* | copilot* | cursor-agent* | amp) echo "$c"; return ;; esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  done
  echo script
}

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT INT TERM

# send <what comes back> <output file>, with the message in $tmp/body; the token goes to curl on its standard input.
send() {
  [ -r "$key" ] || { echo "valerie: no token here; run \`valerie remote add\` on the computer with Valerie" >&2; exit 1; }
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$(cat "$key")" |
    curl -sS -m 700 -K - -o "$2" -w '%{http_code}' -H "Accept: $1" -H 'Content-Type: application/json' \
      -H "X-Valerie-Program: $(who)" --data-binary "@$tmp/body" "$here") ||
    { echo "valerie: can't reach the browser: Valerie is closed over there, or the tunnel is down (\`valerie remote\` there says)" >&2; exit 1; }
}

call() {
  printf '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"%s","arguments":%s}}' "$1" "$2" > "$tmp/body"
  send text/plain "$tmp/out"
  if [ "$code" = 200 ]; then cat "$tmp/out"; echo; else cat "$tmp/out" >&2; echo >&2; exit 1; fi
}

case "$1" in
  open)
    [ -n "$2" ] || { usage; exit 1; }
    out=$(call open_tab "{\"hidden\":true,\"url\":$(printf '%s\n' "$2" | quote)}") || exit 1
    t=$(printf '%s' "$out" | tr -d '\n' | sed -n 's/.*"tab": *\([0-9][0-9]*\).*/\1/p')
    echo "tab $t"
    [ -n "$t" ] && call snapshot "{\"tab\":$t}"
    ;;
  read)
    shift
    page= about=
    while [ $# -gt 0 ]; do
      case "$1" in
        --focus) about=",\"focus\":$(printf '%s\n' "$2" | quote)"; shift ;;
        *) page=$1 ;;
      esac
      [ $# -gt 0 ] && shift
    done
    case "$page" in
      '') call read_page "{\"format\":\"markdown\"$about}" ;;
      *[!0-9]*) call fetch_page "{\"url\":$(printf '%s\n' "$page" | quote)$about}" ;;
      *) call read_page "{\"format\":\"markdown\",\"tab\":$page$about}" ;;
    esac
    ;;
  call)
    case "$2" in
      '' | -h | --help)
        printf '{"jsonrpc":"2.0","id":1,"method":"valerie-tools"}' > "$tmp/body"
        send text/plain "$tmp/out"; cat "$tmp/out"; echo ;;
      *)
        case "$3" in
          -h | --help)
            printf '{"jsonrpc":"2.0","id":1,"method":"valerie-tools","params":{"name":"%s"}}' "$2" > "$tmp/body"
            send text/plain "$tmp/out"; cat "$tmp/out"; echo ;;
          '') call "$2" '{}' ;;
          *) call "$2" "$3" ;;
        esac ;;
    esac
    ;;
  script)
    if [ -n "$2" ] && [ "$2" != - ]; then s=$(quote < "$2"); else s=$(quote); fi
    call run_script "{\"script\":$s}"
    ;;
  screenshot)
    [ "$2" = --tab ] && shift
    [ -n "$2" ] || { usage; exit 1; }
    f=${3:-valerie-$(date +%H%M%S).png}
    printf '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"screenshot","arguments":{"tab":%s}}}' "$2" > "$tmp/body"
    send image/png "$tmp/out"
    if [ "$code" = 200 ]; then mv "$tmp/out" "$f" && echo "$f"; else cat "$tmp/out" >&2; echo >&2; exit 1; fi
    ;;
  *) usage ;;
esac
