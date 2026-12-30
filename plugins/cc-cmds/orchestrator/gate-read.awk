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
# The rows are kept by number and joined on the way out. Appending each to one
# growing string copies the string every time.
substr($0, 1, 3) == "- `" {
  if (index($0, "\036")) { bad = 1; exit }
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
