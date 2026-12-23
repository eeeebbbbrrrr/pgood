# Sourced by the probes of this area after copying common/ beside probe.sh.

# project MAJOR   blanks the author's annotations in place, as the tool will before every build
project() { awk -v major="$1" -f project.awk geo/src/geo.blood > geo.projected && mv geo.projected geo/src/geo.blood || exit 1; }

# with_server   the generated bindings in place of the stand-in, and rt.so from the workspace. Later, `library OUT`
# builds it again from the sources as they are then.
with_server() { project "$PG_MAJOR"; rm -r pgsys workspace.blood
  MEMBERS="pgood geo glue" BUILD_ONLY=1 MODULE="geo 1.0"; . "$PROBES/runtime/common/build.sh"; }

# image   a relocated view of the server, so that extensions can be installed without touching the real one.
# Postgres finds its directories from where its executable is. Sets PG_BIN, EXTDIR, LIBDIR and SUFFIX.
image() { local b s l r=$WORK/i f
  b=$("$PG_BIN/pg_config" --bindir) s=$("$PG_BIN/pg_config" --sharedir) l=$("$PG_BIN/pg_config" --pkglibdir)
  mkdir -p "$r$b" "$r$l" "$r$s/extension"
  for f in postgres initdb pg_ctl psql; do must cp -L "$b/$f" "$r$b/$f"; done
  for f in "$s"/*; do [ "${f##*/}" = extension ] || ln -s "$f" "$r$s/"; done
  ln -s "$s"/extension/* "$r$s/extension/"; ln -s "$l"/* "$r$l/"
  f=$(ls "$l"/plpgsql.*); SUFFIX=.${f##*.}; PG_BIN=$r$b EXTDIR=$r$s/extension LIBDIR=$r$l; }

# says LABEL REGEX CMD..   the command's output must match
says() { local l=$1 r=$2; shift 2; "$@" > said.txt 2>&1; has "$l" "$r" said.txt; }
