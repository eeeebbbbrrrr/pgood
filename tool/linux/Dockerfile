# Debian with Blood, clang and the PGDG servers. Built by ./run, with tool/ as the context.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl clang lld llvm binutils libc6-dev libicu-dev perl procps git make postgresql-common \
 && /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y \
 && sed -i 's/^create_main_cluster.*//; $ a create_main_cluster = false' /etc/postgresql-common/createcluster.conf \
 && for v in 15 16 17 18 19; do apt-get install -y --no-install-recommends postgresql-$v postgresql-server-dev-$v || exit 1; done
# A released Blood compiles the one that Aorta needs.
COPY blood /tmp/blood
ARG BLOOD_JOBS=8
RUN . /tmp/blood/pin && export HOME=/tmp/home BLOOD_JOBS && mkdir $HOME \
 && curl -fsSL https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh -o /tmp/i.sh && sh /tmp/i.sh --version $BLOOD_SEED --root /tmp/seed \
 && SEED=/tmp/seed/bin/blood bash /tmp/blood/build.sh /opt/blood && chmod -R a+rX /opt/blood && rm -rf /tmp/* && useradd -m dev
ENV PATH=/opt/blood:$PATH
# What building Postgres itself needs, for the live test and ./strict, and clang's AddressSanitizer.
RUN apt-get update && apt-get install -y --no-install-recommends bison flex libreadline-dev zlib1g-dev pkg-config libclang-rt-$(clang -dumpversion | cut -d. -f1)-dev
USER dev
