# The gate's one-pass reading of a run ledger.
#
#   LC_ALL=C awk -f gate-read.awk <ledger>
#
# prints every series the ledger holds and its rows, each piece followed by the
# byte 036: a series name, then its rows in ledger order joined by newlines, then
# the next name. A row is a line that starts with "- `<series>`", so the rows of
# a series are the lines `grep -E '^- `<series>`'` prints for it.
#
# A ledger that holds the byte 036 cannot be cut at it: nothing is printed and
# the exit status is 1, and the caller reads each series by itself.
#
# A row that is not valid UTF-8 takes the same way out. GNU grep in a UTF-8
# locale leaves such a line out of its output and the macOS grep prints it, so
# only the caller's own `grep` gives the answer this host gives. The pattern
# spells the valid sequences as bytes, which is what LC_ALL=C makes them here.
#
# The rows are kept by number and joined on the way out. Appending each to one
# growing string copies the string every time.
substr($0, 1, 3) == "- `" {
  if (index($0, "\036")) { bad = 1; exit }
  if ($0 !~ /^([\001-\177]|[\302-\337][\200-\277]|\340[\240-\277][\200-\277]|[\341-\354\356\357][\200-\277][\200-\277]|\355[\200-\237][\200-\277]|\360[\220-\277][\200-\277][\200-\277]|[\361-\363][\200-\277][\200-\277][\200-\277]|\364[\200-\217][\200-\277][\200-\277])*$/) { bad = 1; exit }
  rest = substr($0, 4)
  p = index(rest, "`")
  if (p < 2) next
  k = substr(rest, 1, p - 1)
  if (!(k in n)) kind[++kinds] = k
  row[k, ++n[k]] = $0
}
END {
  if (bad) exit 1
  for (i = 1; i <= kinds; i++) {
    k = kind[i]
    printf "%s\036%s", k, row[k, 1]
    for (j = 2; j <= n[k]; j++) printf "\n%s", row[k, j]
    printf "\036"
  }
}
