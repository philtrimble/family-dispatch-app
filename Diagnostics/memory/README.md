# Memory measurement

A 50-hour footprint trace of the board running unattended on the kitchen Mac, the script
that produced it, and the analysis that reads it. Kept because the conclusion took three
wrong turns to reach, and each wrong turn is worth not repeating.

## Files

| File | What it is |
|---|---|
| `sample.sh` | The sampler. Ran on the kitchen Mac out of `/tmp/dbmem/`. |
| `footprint.tsv` | Raw output. Four runs; the last is build 88, 202 samples over 50.3h. |
| `analyze.py` | Splits runs, fits slopes, prints hourly means. `python3 analyze.py footprint.tsv` |

## The finding

Build 88, 19-21 December 2026, 50.3 hours, untouched:

| Window | Slope | R² |
|---|---|---|
| whole run | **+0.199 MB/h** | 0.438 |
| excluding warm-up hour | +0.169 MB/h | 0.430 |

**There is a real drift of roughly 0.2 MB/h — about 4.8 MB/day.** It is shallow, it is not
a runaway, and it does not threaten a Mac mini that gets restarted occasionally. But it is
a trend, not noise.

What makes that conclusion safe is the *sequence*, not any single fit:

| Uptime | Slope | R² |
|---|---|---|
| 31.3h | +0.237 MB/h | 0.263 |
| 45.9h | +0.196 MB/h | 0.380 |
| 50.3h | +0.199 MB/h | 0.438 |

The slope held steady while R² climbed. That is what a real trend does as samples
accumulate. Noise around a flat line does the opposite — more data washes a spurious slope
out. A single fit at any one of those three moments would have been unconvincing on its own.

## Four ways this was got wrong first

**`ps rss` is not the measurement.** It counts shared framework pages (~317 MB here) that
come and go with system-wide paging, and reads about double the real number. It triggered
the original false leak alarm. `vmmap --summary`'s *physical footprint* (~170 MB) is what
macOS uses for memory pressure and jetsam, and the only figure worth trending.

**Never fit two endpoints.** First-and-last cannot tell a trend from where the noise landed.
`analyze.py` fits every sample, and prints sub-windows so a single flattering window cannot
carry the conclusion alone.

**The peak column is a high-water mark.** `vmmap`'s peak footprint only ever rises, so its
growth is the worst single excursion and never evidence of a climb. It was quoted once as if
it corroborated a trend. It cannot corroborate anything.

**A plateau is only as long as the window.** At 31h the run looked flat and was reported as
"settled". Hours 31-50 climbed steadily. The honest phrasing is "flat across the hours
observed", never "flat".

## A trap worth knowing

Sampling keys off `pgrep -x DayBoard` — the **executable** name, which is `PRODUCT_NAME` and
stays `DayBoard` however the app is renamed for users. That is why this survived the rename
to Dayview Cam untouched.

A sibling probe matched `kCGWindowOwnerName`, which follows `CFBundleName`. The rename
silently emptied it, and a diagnostic returning nothing looked exactly like the board's
window having disappeared. **Key diagnostics off identifiers, never off display names** — or
accept a PID, as that probe now does.

## Re-running it

```sh
scp sample.sh kitchen@macmini.localdomain:/tmp/dbmem/
ssh kitchen@macmini.localdomain 'mkdir -p /tmp/dbmem && nohup /tmp/dbmem/sample.sh >/dev/null 2>&1 &'
```

Leave it a day at minimum. Four hours of flat means nothing; this run looked settled at 31
hours and was not. `/tmp` is cleared on reboot, so copy `footprint.tsv` off before then if
the run matters.
