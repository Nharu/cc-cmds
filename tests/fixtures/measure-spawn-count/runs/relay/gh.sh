#!/bin/bash
# gh.sh api <path> — the stand-in `gh` of a job count: one workflow run with one
# job running, answered at once and with builtins alone.
case "$2" in
  */jobs\?*) printf '%s\n' '{"total_count":1,"jobs":[{"labels":["ubuntu-latest"],"status":"in_progress","conclusion":null}]}' ;;
  *status=in_progress*) printf '%s\n' '{"total_count":1,"workflow_runs":[{"id":1,"head_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","event":"push","created_at":"2026-01-01T00:00:00Z"}]}' ;;
  *status=queued*) printf '%s\n' '{"total_count":0,"workflow_runs":[]}' ;;
  *) exit 1 ;;
esac
