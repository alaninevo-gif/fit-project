#!/bin/bash
# analyse.sh - read data/dataset.csv and write data/findings.json.
# The findings follow the research questions in SOURCE.md.
# A "promotion" here is one every customer can use: club_id 0, no coupon, price above 0.
set -euo pipefail
cd "$(dirname "$0")/.."

IN=data/dataset.csv
OUT=data/findings.json
[ -s "$IN" ] || { echo "analyse.sh: $IN not found, run bin/normalise.sh first" >&2; exit 1; }

# Columns of the dataset: $1 date, $2 chain, $4 barcode, $5 regular price, $7 promotion id,
# $10 promo price, $12 minimum quantity, $15 club, $16 coupon, $17 USD/ILS

# Table 1: one line per day and chain.
daily=$(awk -F, '
    NR == 1 { next }
    {
        k = $1 "," $2
        usd[k] = $17
        if (!item[k,$4]++) items[k]++
    }
    $7 != "" && $15 == 0 && $16 == 0 && $10 > 0 {
        unit = $10; if ($12 > 1) unit = $10 / $12          # "2 for 25" is 12.5 each
        if (!promo[k,$7]++) promos[k]++
        if (!onsale[k,$4]++) on[k]++
        sum[k] += 100 * (1 - unit / $5); rows[k]++
    }
    END {
        for (k in items)
            printf "%s,%d,%d,%d,%.2f,%s\n", k, items[k], promos[k], on[k], sum[k]/rows[k], usd[k]
    }' "$IN" | sort)

# Table 2: is a promotion really cheaper than the lowest regular price of the last 14 days?
real=$(awk -F, '
    function day(d) { return mktime(substr(d,1,4) " " substr(d,6,2) " " substr(d,9,2) " 12 0 0") / 86400 }
    FNR == 1  { next }
    NR == FNR { price[$2,$4,int(day($1))] = $5; next }
    $7 != "" && $15 == 0 && $16 == 0 && $10 > 0 {
        unit = $10; if ($12 > 1) unit = $10 / $12
        low = $5; today = int(day($1))
        for (i = today - 14; i < today; i++)
            if (($2,$4,i) in price && price[$2,$4,i] + 0 < low + 0) low = price[$2,$4,i]
        all[$2]++
        if (unit < low - 0.001) good[$2]++
    }
    END { for (c in all) printf "%s,%d,%.2f\n", c, all[c], 100 * good[c] / all[c] }' "$IN" "$IN" | sort)

# jq turns the two tables into JSON and adds the averages per chain.
jq -n --arg daily "$daily" --arg real "$real" '
def avg(f): map(f) | add / length;
def corr(f; g):   # Pearson correlation between two fields
    avg(f) as $x | avg(g) as $y
    | (map((f - $x) * (g - $y)) | add) as $xy
    | (map((f - $x) * (f - $x)) | add) as $xx
    | (map((g - $y) * (g - $y)) | add) as $yy
    | if $xx * $yy == 0 then null else $xy / (($xx * $yy) | sqrt) end;
def summary: { days: length, promotions_per_day: avg(.promotions),
               items_on_promo_pct: avg(100 * .items_on_promo / .items),
               discount_pct: avg(.discount_pct) };

($daily | split("\n") | map(split(",") | {date: .[0], chain: .[1], items: (.[2]|tonumber),
    promotions: (.[3]|tonumber), items_on_promo: (.[4]|tonumber), discount_pct: (.[5]|tonumber),
    usd_ils: (.[6]|tonumber)})) as $d
| {
  cheaper_than_last_14_days: ($real | split("\n") | map(split(",") |
      {chain: .[0], checked: (.[1]|tonumber), pct_really_cheaper: (.[2]|tonumber)})),
  chains: ($d | group_by(.chain) | map({
      chain: .[0].chain,
      all_days: summary,
      hanukkah:  (map(select(.date >= "2026-12-05" and .date <= "2026-12-12")) | summary),
      other_days: (map(select(.date < "2026-12-05" or .date > "2026-12-12")) | summary),
      usd_correlation_with_promotions: corr(.usd_ils; .promotions) })),
  daily: $d
} | walk(if type == "number" then (. * 1000 | round) / 1000 else . end)
' > "$OUT"
echo "analyse.sh: wrote $OUT"
