# Sourced by a probe; PACKAGE is the package to add each program to, by default this directory. `wrong` holds one program per heading, `=== CODE: what is wrong`; each must be refused with that code.
awk '/^=== /{n++; sub(/^=== /, ""); print > ("w" n ".head"); print "namespace wrong" > ("w" n ".body"); next} {print > ("w" n ".body")}' wrong
D=${PACKAGE:-.}
runs "control: the correct program is accepted" blood check "$D"
n=1; while [ -f w$n.head ]; do
  code=$(sed 's/:.*//' w$n.head); cp w$n.body "$D/src/w.blood"
  rejects "$(sed 's/^[a-z_]*: //' w$n.head)" "rejected $code" blood check "$D"
  n=$((n + 1))
done
is "every wrong program was tried" "$(grep -c '^=== ' wrong)" $((n - 1))
