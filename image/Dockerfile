ARG BASE=debian:bookworm-slim

# libfaketime from source: the 0.9.10 package in Debian/Ubuntu breaks Python 3.11+
# time.sleep() (clock_nanosleep -> EINVAL). Fixed upstream, not yet released.
FROM ${BASE} AS libfaketime
ARG LIBFAKETIME_REF=8dafe09d0aa119fd34f3f2377b04e75643b9c370
COPY chronos-defaults.c /chronos-defaults.c
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential git ca-certificates \
 && git clone https://github.com/wolfcw/libfaketime /src \
 && git -C /src checkout "$LIBFAKETIME_REF" \
 && cat /chronos-defaults.c >> /src/src/libfaketime.c \
 && make -C /src/src PREFIX=/usr/local LIBDIRNAME=/lib/faketime \
 && make -C /src/src PREFIX=/usr/local LIBDIRNAME=/lib/faketime install

FROM ${BASE}

# Debian (glibc), not Alpine: libfaketime does not work with musl or static binaries.
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 procps ca-certificates curl git \
 && rm -rf /var/lib/apt/lists/*

ENV TZ=UTC \
    FAKETIME_TIMESTAMP_FILE=/chronos/clock \
    FAKETIME_NO_CACHE=1 \
    FAKETIME_SKIP_CMDS=chronos-py \
    FAKETIME_DISABLE_SHM=1
# FAKETIME_DISABLE_SHM: otherwise daemons started from `chronos exec` share a semaphore
# owned by that exec; when it exits, forked children (Postgres backends) crash.
# These four are also compiled in as defaults (chronos-defaults.c) for processes
# launched with a clean environment, such as pg_ctlcluster.
# Do NOT set FAKETIME_DONT_FAKE_MONOTONIC: it makes every Python 3.11+ sleep fail with EINVAL.

COPY --from=libfaketime /usr/local/lib/faketime /usr/local/lib/faketime
COPY chronos-agent /usr/local/bin/chronos-agent
COPY entrypoint.sh /usr/local/bin/chronos-entrypoint

RUN chmod +x /usr/local/bin/chronos-agent /usr/local/bin/chronos-entrypoint \
 && mkdir -p /usr/local/lib/chronos && cp "$(readlink -f /usr/bin/python3)" /usr/local/lib/chronos/chronos-py \
 && mkdir -p /chronos /etc/chronos /var/log/chronos \
 && echo "+0" > /chronos/clock && chmod 644 /chronos/clock \
 && printf '# m h dom mon dow command   (times are virtual, UTC)\n' > /etc/chronos/crontab \
 && touch /var/log/chronos/jobs.log \
 && echo /usr/local/lib/faketime/libfaketime.so.1 > /etc/ld.so.preload

WORKDIR /root
ENTRYPOINT ["chronos-entrypoint"]
CMD ["sleep", "infinity"]
