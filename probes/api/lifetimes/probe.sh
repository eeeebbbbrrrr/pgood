# proves: API-P3, API-P4, API-P5: the checker refuses handles used after they end, locks and connections never released, and services an entry lacks
# needs: blood
. "$PROBES/api/common/wrong.sh"
# A limit the design must respect: the checker reads the callee's body, not the word `mut`.
cp quiet.blood src/w.blood
runs "limit: rows stay readable after a \`mut\` call whose body writes nothing" blood check .
