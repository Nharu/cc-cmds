#!/usr/bin/env bash
# Loops the wait-loop enumeration must and must not report. Never run.
one_line() { while :; do sleep 1; done; }
condition() {
  while [ -e "$1" ] && [ "$n" -lt 9 ]; do
    n=$((n + 1))
    sleep "$2"
  done
}
do_below() {
  until [ -e "$1" ]
  do
    sleep 1
  done
}
timed_read() {
  while :; do
    IFS= read -r -t "$1" line <&3 || break
  done
}
joined_option() { while IFS= read -rt 5 line; do :; done; }
through_for() {
  while :; do
    for x in a b; do sleep 1; done
  done
}
pauser() { sleep 1; }
calls_pauser() { while busy; do pauser; done; }
innermost() {
  while read -r line; do
    outer_only=1
  done < "$1"
  while :; do
    until ready; do sleep 1; done
    break
  done
}
in_substitution() { x=$(while :; do sleep 1; done); }
no_pause() { while read -r line; do echo "sleep 1"; done < "$1"; }
quoted_word() {
  while :; do
    # sleep 1
    printf '%s\n' 'read -t 1' "while sleep"
    break
  done
}
for_only() { for x in a b; do sleep 1; done; }
after_loop() {
  while :; do break; done
  sleep 1
}
here_document() {
  while :; do
    cat <<'EOF'
sleep 1
done
EOF
    break
  done
}
keyword_patterns() {
  case "$1" in
    while|done|esac|'}') return 0 ;;
    for) return 1 ;;
  esac
}
until ready; do sleep 1; done
