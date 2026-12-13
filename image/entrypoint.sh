#!/bin/sh
# Restore the snapshot time (if this container comes from a snapshot) before
# starting services, so they never boot with the wrong date. Then start the cron daemon.
chronos-agent boot >>/var/log/chronos/agent.log 2>&1
chronos-agent daemon >>/var/log/chronos/agent.log 2>&1 &
exec "$@"
