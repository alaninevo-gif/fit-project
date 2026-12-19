#!/bin/bash
# gaps.sh - print the date and time of every daily sample missing from raw/.
# collect.sh runs once a day at 05:35.

# Move to the project root (one level above bin/)
cd "$(dirname "$0")/.."

RUN_TIME="05:35"                                # cron time of collect.sh (UTC)
FIRST=$(ls raw/*/0535.tar | sort | head -n 1 | cut -d/ -f2)   # first day collected by cron
LAST=$(date -u -d "yesterday" +%Y-%m-%d)        # last full day (today's run may not be done)

# No samples at all: nothing to check
[ -z "$FIRST" ] && exit 1

# Go over every day from FIRST to LAST and print the days with no folder
day="$FIRST"
while [ ! "$day" \> "$LAST" ]; do
    if [ ! -e "raw/$day" ]; then
        echo "$day $RUN_TIME UTC"
    fi
    day=$(date -u -d "$day + 1 day" +%Y-%m-%d)
done
