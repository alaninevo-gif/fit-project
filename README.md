# Fundamentals of IT - Semester Project

Students: Nevo Alani, Ori Mor

Repository: https://github.com/alaninevo-gif/fit-project

## What we collect and why

Israeli supermarket chains must publish their current prices and promotions every day, but only
the current files are online, so the history is lost. Once a day we collect the full price and
promotion files of two large branches in Rishon LeZion: one of **Shufersal** (a mainstream chain)
and one of **Rami Levy** (a discount chain). We also collect the Bank of Israel USD/ILS rate as
context. Our goal is to compare the chains' promotion strategies: whether their "deals" are really
cheaper than the regular price, which chain runs more and deeper promotions, whether this
changes around Hanukkah, and whether the dollar rate affects promotions or base prices.

The sources, access methods and samples are described in [SOURCE.md](SOURCE.md).

## What broke

### No samples from 2026-12-19 to 2026-12-25

**The problem.** The daily cron job on the course server ran, but saved nothing for seven days.
Some sources were blocked on the server, and `collect.sh` saves a sample only when all five files
download, so one blocked source lost the whole day.

**How we found it** (2026-12-25, without changing anything on the server):

1. The last sample in `raw/` on the server was from 2026-12-18.
2. `collect.log` had `got HTTP 000` (no connection) errors for the Bank of Israel, Shufersal and
   Rami Levy.
3. `/etc/hosts` on the server pointed `url.publishedprices.co.il` (Rami Levy) to `0.0.0.0`.
   A similar line for `prices.shufersal.co.il` was there, commented out.

**The fix.** We did not try to get around the block. We reported it to the lecturer by email, and it
was removed. On 2026-12-26 all three sources answered with HTTP 200 and the 05:35 UTC run saved
a full sample again.

**What was lost.** The chains publish only their current files, so the seven missing days cannot
be collected again.
