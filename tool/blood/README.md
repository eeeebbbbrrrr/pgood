# The Blood that Aorta needs

Aorta needs a build of Blood that is not in a release yet. It adds `blood build --host-trap`, which calls C at the moment of a trap. In released 0.0.22 a trap returns to C through a jump buffer, and every call from Postgres pays for that: up to three times what pgrx costs. Without it no extension builds.

[`install.sh`](../../install.sh) does all of this for users. In a checkout, [`build.sh`](build.sh) builds the commit that [`pin`](pin) names. You need `git`, clang and Blood 0.0.22, which compiles the new one:

```sh
SEED=/path/to/0.0.22/blood tool/blood/build.sh     # a few minutes; BLOOD_JOBS=4 limits the cores
export PATH="$PWD/.dev/blood-<commit>:$PATH"          # the line that it prints
```

Both report version 0.0.22. [`tool/linux/run`](../linux/run) builds the same commit in its container.

To move to another commit, change it in `pin`, with the release that compiles it and its checksums if that changes too, and in every `package.blood` under `tool/` that takes a package from Blood, run `blood pkg lock` in `tool/`, then run all tests.
