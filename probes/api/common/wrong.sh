# Sourced by a probe. `wrong` holds one program per heading, `=== CODE: what is wrong`; each must be refused with that code.
awk '/^=== /{n++; sub(/^=== /, ""); print > ("w" n ".head"); print "namespace wrong" > ("w" n ".body"); next} {print > ("w" n ".body")}' wrong
runs "control: the correct program is accepted" blood check .
n=1; while [ -f w$n.head ]; do
  code=$(sed 's/:.*//' w$n.head); cp w$n.body src/w.blood
  rejects "$(sed 's/^[a-z_]*: //' w$n.head)" "rejected $code" blood check .
  n=$((n + 1))
done
is "every wrong program was tried" "$(grep -c '^=== ' wrong)" $((n - 1))
