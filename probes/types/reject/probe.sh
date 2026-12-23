# proves: TYPES-P4: views and handles are refused once what they borrow from is gone, through every kind of holder; and which limits of the checker the design works around
# needs: blood
mkdir -p src; cp "$PROBES"/types/common/pg.blood "$PROBES"/types/common/flat.blood "$PROBES"/types/state/src/held.blood src/
awk '/^\/\/# /{n = sprintf("case%02d", ++k); print substr($0, 5) > (n ".head"); next} {print > (n ".body")}' cases.blood
ls case*.head > /dev/null || bad "no cases"
for h in case*.head; do
  want=$(sed 's/ : .*//' "$h"); label=$(sed 's/^[^:]* : //' "$h")
  cat prelude.blood "${h%.head}.body" > src/case.blood
  if [ "$want" = ok ]; then runs "$label" blood check .; else rejects "$label" "$want" blood check .; fi
done
