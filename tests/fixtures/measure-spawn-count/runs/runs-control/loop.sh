#!/usr/bin/env bash
# The run-count twin's positive control: one `cat` for each run the session
# index lists, the per-run cost the twin exists to catch. The twin adds its runs
# to the index, so its count must be its own plus one per added run.
idx=$1
while IFS= read -r id; do
  cat "$XDG_STATE_HOME/cc-cmds/run/$id/S1.pid" > /dev/null
done < "$idx"
