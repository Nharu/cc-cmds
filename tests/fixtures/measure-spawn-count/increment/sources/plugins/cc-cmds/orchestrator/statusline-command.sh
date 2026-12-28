# The interval lines `measure-spawn-count.sh --increment` reads, with values of
# their own.
jq '.statusLine.refreshInterval = 10'
