#!/usr/bin/env bash
# facts.sh <variable> <script> [<argument>…] — run a screen script the way the
# observer runs it to compute its facts: with its own facts variable set, and
# without the other script's.
export "$1=1"
shift
exec "$BASH" "$@"
