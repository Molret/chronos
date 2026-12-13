ARG BASE=debian:bookworm-slim
FROM ${BASE}

# Debian (glibc), not Alpine: libfaketime does not work with musl or static binaries.
RUN apt-get update \
 && apt-get install -y --no-install-recommends faketime python3 procps ca-certificates curl git \
 && rm -rf /var/lib/apt/lists/*

ENV TZ=UTC \
    FAKETIME_TIMESTAMP_FILE=/chronos/clock \
    FAKETIME_NO_CACHE=1 \
    FAKETIME_SKIP_CMDS=chronos-py
# Do NOT set FAKETIME_DONT_FAKE_MONOTONIC: it makes every Python 3.11+ sleep fail with EINVAL.

COPY chronos-agent /usr/local/bin/chronos-agent
COPY entrypoint.sh /usr/local/bin/chronos-entrypoint

RUN chmod +x /usr/local/bin/chronos-agent /usr/local/bin/chronos-entrypoint \
 && mkdir -p /usr/local/lib/chronos && cp "$(readlink -f /usr/bin/python3)" /usr/local/lib/chronos/chronos-py \
 && mkdir -p /chronos /etc/chronos /var/log/chronos \
 && echo "+0" > /chronos/clock && chmod 644 /chronos/clock \
 && printf '# m h dom mon dow command   (times are virtual, UTC)\n' > /etc/chronos/crontab \
 && touch /var/log/chronos/jobs.log \
 && find /usr/lib -name libfaketime.so.1 | head -1 > /etc/ld.so.preload \
 && test -s /etc/ld.so.preload

WORKDIR /root
ENTRYPOINT ["chronos-entrypoint"]
CMD ["sleep", "infinity"]
