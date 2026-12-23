# proves: TYPES-P6: one generic get<T> works over a service without generic operations, and SqlType can be implemented for slices and views
# needs: blood
blood test . > out 2>&1
has "both tests pass" 'passed=2 failed=0' out
lacks "neither is refused" 'refused=[1-9]' out
cat >> src/cells.blood <<'S'
pub fn wrong(row: u64) -> Option<bool> needs { Mem } fails { Error } { get<bool>(row, 1)? }
S
rejects "control: a type with no decoder is refused" FromCell blood check .
sed -i.bak -e '$d' -e 's/w: 42/w: 41/' src/cells.blood
rejects "control: a wrong value fails the test" "assert failed" blood test .
