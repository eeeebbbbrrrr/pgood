# Sourced by the probes here: builds the analyzer from this checkout and gives them ways to read its output.
cp -R "$PROBES/../tool/analyze" "$WORK/analyze"; rm -rf "$WORK/analyze/.blood"
must sh -c "cd '$WORK/analyze' && blood build analyze.main -o '$WORK/analyzer'"
analyzer() { "$WORK/analyzer" "$@"; }
fact() { grep "^{\"function\":\"$2\"," "$1"; }                                      # fact FILE FUNCTION
value() { fact "$1" "$2" | sed -nE "s/.*\"$3\":(\"[^\"]*\"|\[[^]]*\]).*/\1/p" | tr -d '"'; }   # value FILE FUNCTION KEY
