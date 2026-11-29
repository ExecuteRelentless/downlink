#!/bin/sh
# Stand-in for `torlnk search` at the process boundary. Driven by env vars:
#   FAKE_MODE      ok (print $FAKE_DOC) | fail (print $FAKE_DOC, exit 1) | slow | big
#   FAKE_ARGS_FILE where to record the arguments, one per line
#   FAKE_PIDFILE   slow mode writes its pid here before sleeping
#   FAKE_COUNT     big mode: how many results to print
#   FAKE_SLOW_CATEGORY  ok mode: a run whose --category is this one hangs (a dead source)
[ -n "${FAKE_ARGS_FILE:-}" ] && printf '%s\n' "$@" > "$FAKE_ARGS_FILE"
case "${FAKE_MODE:-ok}" in
  ok)
    case " $* " in *" --category ${FAKE_SLOW_CATEGORY:-none} "*) [ -n "${FAKE_PIDFILE:-}" ] && echo $$ >> "$FAKE_PIDFILE"; exec sleep 30 ;; esac
    cat "$FAKE_DOC" ;;
  fail) cat "$FAKE_DOC"; exit 1 ;;
  slow) echo $$ > "$FAKE_PIDFILE"; exec sleep 30 ;;
  big)
    # Fill stderr well past a pipe buffer first: a runner that drains stdout
    # before stderr deadlocks here.
    awk 'BEGIN { for (i = 0; i < 4000; i++) print "noise line " i " ................................................" }' >&2
    awk -v n="${FAKE_COUNT:-3000}" 'BEGIN {
      printf "{\"query\":\"big\",\"category\":\"all\",\"count\":%d,\"sources\":{\"yts\":{\"ok\":true,\"count\":%d,\"error\":null,\"code\":null}},\"results\":[", n, n
      for (i = 0; i < n; i++) {
        if (i > 0) printf ","
        printf "{\"infoHash\":\"%040d\",\"name\":\"Result number %d with a reasonably long release name\",\"sizeBytes\":%d,\"seeders\":%d,\"leechers\":1,\"source\":\"yts\",\"magnet\":\"magnet:?xt=urn:btih:%040d&dn=result\",\"added\":1700000000}", i, i, i * 1000, i, i
      }
      print "]}"
    }'
    ;;
esac
