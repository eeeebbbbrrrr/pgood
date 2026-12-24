# Makes Aorta's Linux archives. AlmaLinux 9 has glibc 2.34, so they also run on Debian 12, Ubuntu 22.04 and all later ones.
FROM almalinux:9
RUN dnf install -y -q clang lld llvm binutils git tar gzip glibc-devel perl-interpreter findutils diffutils which && dnf clean all
COPY blood /tmp/blood
ARG BLOOD_JOBS=8
# For any x86-64 processor, as the archive promises. Blood's default needs AVX2.
ENV BLOOD_CPU=generic
RUN . /tmp/blood/pin && export HOME=/tmp/home BLOOD_JOBS && mkdir $HOME \
 && curl -fsSL https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh -o /tmp/i.sh && sh /tmp/i.sh --version $BLOOD_SEED --root /tmp/seed \
 && SEED=/tmp/seed/bin/blood bash /tmp/blood/build.sh /opt/blood && chmod -R a+rX /opt/blood && rm -rf /tmp/* && useradd -m dev
ENV PATH=/opt/blood:$PATH
USER dev
