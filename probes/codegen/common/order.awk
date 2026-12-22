# awk -f order.awk nodes.sql: the install script, ordered as 04, section 8.2: Kahn's algorithm, ties broken by kind,
# then name. A cycle is an error that names its members. -v edges=0 ignores dependencies, as a control.
BEGIN { split("schema typeshell typedef enum composite domain function operator cast opfamily opclass aggregate custom", k, " "); for (i in k) rank[k[i]] = i + 0 }
/^--@ / {
  sub(/^--@ /, ""); split($0, part, " : "); id = part[1]; name[++n] = id; have[id] = 1
  key[id] = sprintf("%02d %s", rank[substr(id, 1, index(id, " ") - 1)], id)
  needs[id] = edges == "0" ? "" : part[2]; next
}
n { text[id] = text[id] $0 "\n" }
END {
  for (left = n; left > 0; left--) {
    best = ""
    for (i = 1; i <= n; i++) {
      id = name[i]; if (done[id]) continue
      m = split(needs[id], dep, "; "); ready = 1
      for (j = 1; j <= m; j++) { if (!(dep[j] in have)) { print "unknown: " dep[j] > "/dev/stderr"; exit 1 }; if (!done[dep[j]]) ready = 0 }
      if (ready && (best == "" || key[id] < key[best])) best = id
    }
    if (best == "") { for (i = 1; i <= n; i++) if (!done[name[i]]) print "cycle: " name[i] > "/dev/stderr"; exit 1 }
    done[best] = 1; printf "%s", text[best]
  }
}
