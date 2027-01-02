#!/usr/bin/env bash
# facts.sh <rows file> <statusline.sh> <run-pane.sh> <session id> — compute the
# facts of both screens of one session the way the observer does: the status
# line first, with the session on its standard input, leaving the pane's three
# lines in the rows file, then the pane over that file. Each script gets its own
# facts variable and not the other's.
rows=$1 sl=$2 pane=$3 sid=$4
CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 CC_SL_PANE_ROWS_OUT="$rows" "$BASH" "$sl"
CC_FACTS_NEXT=1 CC_PANE_FACTS_OUT=1 CC_PANE_SL_ROWS="$rows" "$BASH" "$pane" "$sid" < /dev/null
