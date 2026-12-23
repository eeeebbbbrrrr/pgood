# Reads a disassembly. Prints "call CALLER CALLEE", "indirect CALLER" and "function NAME".
# In a stripped server a local function has no name, and objdump shows it as part of the exported one
# before it, both where it is and where it is called. So its calls count for that one too: the result
# proves less, but what it proves holds. GCC also moves error paths away and reaches them with a
# conditional jump, so on Linux every branch counts.
function plainname(s) { sub(/@.*/, "", s); sub(/\+0x.*/, "", s); if (mac) sub(/^_/, "", s); return s }
mac && /^[^ \t0].*:$/ { cur = plainname(substr($0, 1, length($0) - 1)); print "function", cur; next }
!mac && /^[0-9a-f]+ <.*>:$/ { cur = $2; gsub(/[<>:]/, "", cur); cur = plainname(cur); print "function", cur; next }
cur == "" { next }
/[ \t](bl|b|call|callq|j[a-z]+)[ \t]/ || (!mac && /[ \t](b\.[a-z]+|cbn?z|tbn?z)[ \t]/) {
    if (match($0, /symbol stub for: [^ ]+/)) { print "call", cur, plainname(substr($0, RSTART + 17, RLENGTH - 17)); next }
    if ($0 ~ /[ \t](call|callq|jmp|jmpq)[ \t]+\*/) { print "indirect", cur; next }
    if (mac) { if ($NF ~ /^_/) print "call", cur, plainname($NF); next }
    if (match($0, /<[^>]+>/)) { t = plainname(substr($0, RSTART + 1, RLENGTH - 2)); if (t != cur) print "call", cur, t }
    next
}
/[ \t](blr|br|blraa[a-z]*|braa[a-z]*)[ \t]/ { print "indirect", cur }
