hq_poll() {
  case "$v" in ''|*[!0-9.]*) v=2 ;; esac
}
hq_wait() {
    if [ $((now - last)) -ge 50 ]; then
      last=$now
    fi
}
