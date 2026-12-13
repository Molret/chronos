#!/bin/sh
# Keep the clock offset from the image (snapshots restore their virtual time).
[ -f /chronos/clock ] || echo "+0" > /chronos/clock
chronos-agent daemon >>/var/log/chronos/agent.log 2>&1 &
exec "$@"
