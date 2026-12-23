# Some of what `pgood` uses is in Blood's repository but not in its release archive: the packages under pkg/
# and the compiler's own source. probes/blood/build.sh keeps them, and probes/run
# sets BLOOD_SRC to them.
[ -d "${BLOOD_SRC:-}/pkg/toml" ] || skip "BLOOD_SRC is not set to a checkout of Blood's source"
take() { local p; mkdir -p pkg; for p in "$@"; do must cp -R "$BLOOD_SRC/pkg/$p" "pkg/$p"; done; }   # take toml tar ..   into this workspace
