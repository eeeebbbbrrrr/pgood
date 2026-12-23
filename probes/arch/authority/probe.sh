# proves: A2, A9, A13: who may hold std.Unsafe, what `caps: []` stops, and whether a fetched package can use `pgood`
# needs: blood
src=$PWD; i=0
new() { i=$((i + 1)); mkdir "$WORK/c$i"; cp -R "$src"/* "$WORK/c$i"; cd "$WORK/c$i"; }   # a fresh copy for each case
edit() { sed "$1" "$2" > e.tmp && mv e.tmp "$2"; }
strip() { local f=$1; shift; for p in "$@"; do edit "$f" $p/package.blood; done; }
raw='pub fn raw() -> u32 needs { pgsys.Raw } { std.ffi.Ptr.from_raw<u32>(pgsys.Shim.block(0)).read() }'
unsafe='needs `std.Unsafe`'

new; runs "the generated shape is accepted: author without ffi, pgood behind allow_ffi" blood check .
new; strip 's/name: "pgood", allow_ffi: true/name: "pgood"/' geo glue
rejects "A2: pgood loses std.Unsafe when no edge to it allows ffi" "$unsafe" blood check .
new; strip 's/, allow_ffi: true//g' glue
rejects "A2: and when the root allows none, whatever the author's package says" "$unsafe" blood check .
new; strip 's/name: "pgood", allow_ffi: true/name: "pgood"/' geo
runs "A2: one unbroken chain from the root is enough" blood check .
new; echo "$raw" >> geo/src/geo.blood
rejects "A2: an author package without ffi cannot use pgsys.Raw" "$unsafe" blood check .
new; echo "$raw" >> geo/src/geo.blood; strip 's/caps: \[\]/caps: [], ffi: Ffi {}/' geo
runs "  control: with ffi: Ffi {} it can" blood check .
new; echo 'pub fn addr() -> u64 needs { pgsys.Shim } { pgsys.Shim.block(0) }' >> geo/src/geo.blood
runs "A2: calling a C shim that returns a number needs no ffi" blood check .

fs='provide { std.sys.SystemFs } { if std.sys.Fs.exists("/") catch { _ => false } { 1 } else { 0 } }'
new; echo "@export(\"geo_fs\") pub fn fs() -> u32 { $fs }" >> glue/src/glue.blood
rejects "A9: caps: [] in glue refuses the file system" 'does not declare capability `.Fs`' blood check .
strip 's/caps: \[\]/caps: [.Fs]/' glue; runs "  control: caps: [.Fs] allows it" blood check .
new; echo "pub fn fs() -> u32 { $fs }" >> geo/src/geo.blood
rejects "A9: caps: [] in the author's package refuses it there too" 'does not declare capability `.Fs`' blood check .
new; strip 's/caps: \[\]/caps: [.Fs]/' geo
rejects "A9: the author cannot ask for more than glue has" "not granted in Dep" blood check .

command -v git >/dev/null || { note "no git: A13 not tried"; return 0 2>/dev/null || exit 0; }
g() { git -C lib -c user.name=probe -c user.email=probe@example.invalid "$@"; }
# fetch DEPS: an extension that uses pgood through a library fetched from Git, whose manifest lists DEPS
fetch() { new; mkdir -p lib/src
  echo "Package { name: \"geoutil\", src: \"src\"$1 }" > lib/package.blood
  printf 'namespace geoutil\npub fn twice(n: u32) -> u32 needs { pgood.Mem } { pgood.Mem.first(n.to_u64()) * 2 }\n' > lib/src/u.blood
  g init -q; g add -A; must g commit -qm one; g tag v1.0.0
  strip "s|deps: \[|deps: [Dep { name: \"geoutil\", source: .Git { url: \"file://$PWD/lib\", tag: \"v1.0.0\" } }, |" geo
  sed 's/pgood.Mem.first(0)/geoutil.twice(0)/' "$src/geo/src/geo.blood" > geo/src/geo.blood; }
fetch ', deps: [Dep { name: "pgood" }]'
rejects "A13: a fetched package cannot list the workspace's pgood as a dependency" "missing transitive lock entry pgood" blood pkg lock
fetch ', deps: [Dep { name: "pgood", source: .Path { path: "../pgood" } }]'
rejects "A13: nor by path" "external package dependencies must use locked names" blood pkg lock
fetch ''; must blood pkg lock
runs "A13: but it can use pgood without listing it (undocumented)" blood check .
echo "$raw" >> lib/src/u.blood; g add -A; must g commit -qm two; g tag v1.0.1
edit 's/v1\.0\.0/v1.0.1/' geo/package.blood; must blood pkg lock
rejects "A13: even so, it can never hold std.Unsafe" "$unsafe" blood check .
