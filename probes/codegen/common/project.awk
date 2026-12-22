# awk -v major=17 -f project.awk: blanks @pg annotations, and units gated to other majors, without moving a byte.
# A stand-in for tool/source with the rules of 00, section 6.3, and 04, section 2.4. It counts brackets outside
# strings and knows no other syntax: gates apply to whole lines, and a gated unit is one line or one { } block.
function spaces(s) { gsub(/./, " ", s); return s }
function blank(i) { L[i] = length(L[i]) < 2 ? spaces(L[i]) : "//" spaces(substr(L[i], 3)) }
function demote(  k) { for (k = 0; k < docs; k++) sub(/\/\/\//, "// ", L[doc[k]]) }
# The line on which the bracket opened at or after line i closes; i itself if none opens there.
function close_of(i, open, shut,  k, c, depth, quoted, n) {
  for (n = i; n <= NR; n++) {
    for (k = 1; k <= length(L[n]); k++) {
      c = substr(L[n], k, 1)
      if (c == "\"" && substr(L[n], k - 1, 1) != "\\") quoted = !quoted
      if (!quoted && c == open) depth++
      if (!quoted && c == shut) depth--
    }
    if (depth <= 0) return n
  }
  print "unterminated unit at line " i > "/dev/stderr"; exit 1
}
{ L[NR] = $0 }
END {
  for (i = 1; i <= NR; i++) {
    if (L[i] ~ /^ *\/\/\//) { doc[docs++] = i; continue }
    if (L[i] ~ /^ *@pg\./ && L[i] !~ /^ *@pg\.[a-z_]+\([^)]*\) *[^ ]/) {   # on lines of its own
      end = close_of(i, "(", ")"); note = ""; short = 0
      for (k = i; k <= end; k++) { note = note L[k]; if (length(L[k]) < 2) short = 1; blank(k) }
      if (short) demote()
      if (note ~ /@pg\.only/) {
        if (match(note, /min: *[0-9]+/) && major < substr(note, RSTART + 4, RLENGTH - 4) + 0) out = 1
        if (match(note, /max: *[0-9]+/) && major > substr(note, RSTART + 4, RLENGTH - 4) + 0) out = 1
      }
      i = end; continue
    }
    if (out) { end = close_of(i, "{", "}"); demote(); for (; i < end; i++) blank(i); blank(i) }
    else while (match(L[i], /@pg\.[a-z_]+\([^)]*\)/)) L[i] = substr(L[i], 1, RSTART - 1) spaces(substr(L[i], RSTART, RLENGTH)) substr(L[i], RSTART + RLENGTH)
    out = docs = 0
  }
  for (i = 1; i <= NR; i++) print L[i]
}
