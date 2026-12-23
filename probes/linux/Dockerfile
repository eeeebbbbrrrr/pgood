# Debian with Blood, clang and the PGDG servers. Built by ./run.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl clang libclang-rt-dev lld llvm valgrind binutils libc6-dev libicu-dev perl procps git postgresql-common \
 && /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y \
 && sed -i 's/^create_main_cluster.*//; $ a create_main_cluster = false' /etc/postgresql-common/createcluster.conf \
 && for v in 15 16 17 18 19; do apt-get install -y --no-install-recommends postgresql-$v postgresql-server-dev-$v || exit 1; done
ARG BLOOD=0.0.19
RUN curl -fsSL https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh -o /tmp/i.sh && sh /tmp/i.sh --version $BLOOD --root /opt/blood && chmod -R a+rX /opt/blood && useradd -m dev
# Some tooling probes build packages from Blood's own repository.
RUN git clone -q --depth 1 -c advice.detachedHead=false -b v$BLOOD https://github.com/anomalyco/blood /opt/blood-src
ENV PATH=/opt/blood/bin:$PATH BLOOD_SRC=/opt/blood-src
USER dev
