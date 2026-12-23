# proves: F7, A10: generated pgapi's shape compiles and runs, wrong programs are refused, layer calls become direct calls in release
# needs: blood
# modes: dev release
blood_lib . l.a
must ${CC:-clang} -w m.c l.a -o m
is "runs against C stubs" "rc=0 value=7 closed=1; failure rc=1; hook rc=0 started=3" "$(./m)"

# What the exported body calls. In a dev build the layer operation is still a function of its own.
objdump -d m | awk '/^[0-9a-f]+ </ {f = $2} f ~ /<_?ext_body_refcount>:/ && /(bl|call|callq)[ \t]/ {print $NF}' > calls
if [ "$MODE" = release ]; then
  has "the body calls the C shims directly" '<_?sh_table_open>' calls
  has "and so does the release of the handle" '<_?sh_table_close>' calls
else
  has "control: the disassembly names the callee" '<_?blood.*glue' calls
  lacks "control: a dev build does not call the shim from the body" 'sh_table_open' calls
fi

with() { rm -rf r; mkdir r; cp -R src package.blood r; { echo 'namespace ext'; cat; } > r/src/w.blood; }
check() { (cd r && blood check .); }
sed 1d reject/1-use-after-close.blood | sed 's/let d = r.get()/let n = pgapi.rd_refcnt(r.get())/; s/pgapi.rd_refcnt(d)/n/' | with
runs "control: program 1, corrected to read before it closes" check
for f in reject/*.blood; do   # the first line names the expected error
  sed 1d "$f" | with
  rejects "refused: $(basename "$f" .blood)" "$(sed -n '1s/.*expect: //p' "$f")" check
done
