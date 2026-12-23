# proves: TOOLING-R1 (packages part), T11: TOML edits keep comments, archives over 64 MiB unpack, unsafe archive paths are refused, checksums and diffs are right
# needs: blood
. "$PROBES/tooling/common/blood-src.sh"; take toml tar diff verify
must blood build tool.main --release -o tool.out

cat > pgood.toml <<'T'
# my file
[postgres]
default = "17"   # keep me
versions = [15, 16, 17]
T
./tool.out set --file pgood.toml --key postgres.default 18 > out
{ echo "was 17"; sed 's/"17"/"18"/' pgood.toml; } > want; same "an edit changes one value and nothing else, comments included" want out
echo 'default = ' > broken.toml; ./tool.out set --file broken.toml --key default 18 > out 2>&1 && bad "control: broken TOML is refused" || ok "control: broken TOML is refused"

# The Postgres source archive unpacks to more than 64 MiB. This stands in for it, so no download is needed.
mkdir big; head -c 70000000 /dev/zero > big/file; COPYFILE_DISABLE=1 tar czf big.tgz big
rejects "control: the default decoder stops at 64 MiB" OutputTooLarge ./tool.out list big.tgz
is "an explicit limit unpacks it" "2 entries, 70000000 bytes" "$(./tool.out list --max-out 1073741824 big.tgz)"
head -c 20000 big.tgz > cut.tgz; rejects "a truncated archive is refused" Truncated ./tool.out list --max-out 1073741824 cut.tgz
if command -v sha256sum > /dev/null; then want=$(sha256sum < big.tgz); else want=$(shasum -a 256 < big.tgz); fi
is "SHA-256 agrees with the system's" "${want%% *}" "$(./tool.out sum big.tgz)"

for n in ../evil /abs a/../../evil link=../../x; do must ./tool.out pack --file p.tgz "$n"; rejects "an entry named $n is refused" Rejected ./tool.out list p.tgz; done
for n in ok/file link=inside; do must ./tool.out pack --file p.tgz "$n"; runs "control: $n is accepted" ./tool.out list p.tgz; done

printf 'a\nb\nc\n' > old; printf 'a\nB\nc\n' > new
./tool.out diff old new > got.diff; if command -v patch > /dev/null; then cp old patched; patch -s patched got.diff 2> err; same "patch(1) accepts our unified diff" new patched; else note "no patch(1) here"; fi
