#!/bin/bash
# Samples the board's physical footprint every 15 minutes (sleep 900 below).
#
# Physical footprint, not `ps rss`: rss counts shared framework pages that come and go with
# system-wide paging, and on this app reads about double the real number. Footprint is what
# macOS itself uses for memory pressure and jetsam, so it is the only one worth trending.
OUT=/tmp/dbmem/footprint.tsv
[ -f "$OUT" ] || printf "ts\telapsed\tfootprint_mb\tpeak_mb\trss_mb\n" > "$OUT"
while true; do
  # Matches the EXECUTABLE name, which is PRODUCT_NAME and stays "DayBoard" however the
  # app is renamed for users. That is why this survived the rename to Dayview Cam while a
  # sibling probe keyed on kCGWindowOwnerName (which follows CFBundleName) silently went
  # blank. Key diagnostics off identifiers, not off display names.
  PID="$(pgrep -x DayBoard | head -1)"
  if [ -n "$PID" ]; then
    ET="$(ps -p "$PID" -o etime= | tr -d " ")"
    RSS="$(ps -p "$PID" -o rss= | tr -d " ")"
    SUM="$(vmmap --summary "$PID" 2>/dev/null | grep -E "^Physical footprint")"
    CUR="$(printf "%s\n" "$SUM" | head -1 | sed -E "s/.*: *//")"
    PEAK="$(printf "%s\n" "$SUM" | tail -1 | sed -E "s/.*: *//")"
    printf "%s\t%s\t%s\t%s\t%.0f\n" "$(date +%H:%M:%S)" "$ET" "$CUR" "$PEAK" "$(echo "$RSS/1024" | bc -l)" >> "$OUT"
  fi
  sleep 900
done
