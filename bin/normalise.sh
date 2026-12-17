#!/bin/bash
# normalise.sh - merge every sample in raw/ into one table: data/dataset.csv
# (the schema is in SOURCE.md, section 3). It takes no parameters and can be run
# from anywhere: it moves to the project root (one level above bin/).
# Running it twice gives the same file: it deletes data/dataset.csv first and
# rebuilds it from raw/ every time.
#
# For every raw/YYYY-mm-dd/HHMM.tar:
#   1. unpack it in a temp folder
#   2. awk turns the XML files into small CSV files (jq and xan do not read XML)
#   3. xan keeps only the barcodes that appear in both branches and adds the promotions
# Then xan stacks all the days, the Israel times are converted to UTC,
# and sort puts the rows in a fixed order.

set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C

OUT=data/dataset.csv
HEADER="sample_date,chain,store_id,item_code,regular_price,price_update_time,promotion_id,group_id,reward_type,promo_price,discount_rate,min_qty,promo_start,promo_end,club_id,is_coupon,usd_ils"

rm -f "$OUT"
mkdir -p data

TMP=$(mktemp -d)
trap 'rm -rf "$TMP" "$OUT.part"' EXIT

# xml_prices FILE CHAIN DAY USD: one row per item (regular price)
xml_prices() {
    zcat "$1" | sed -e '1s/^\xEF\xBB\xBF//' -e 's/\r$//' | awk -v chain="$2" -v day="$3" -v usd="$4" '
        function val(s) { sub(/^[^>]*>/, "", s); sub(/<.*$/, "", s); gsub(/^ +| +$/, "", s); return s }
        BEGIN { print "sample_date,chain,store_id,item_code,regular_price,price_update_time,usd_ils" }
        /<StoreID>/ && store == "" { store = val($0) }
        /<Item>/ { code = ""; price = ""; upd = "" }
        /<ItemCode>/ { code = val($0) }
        /<ItemPrice>/ { price = val($0) }
        /<PriceUpdateTime>/ { upd = val($0) }
        /<\/Item>/ && code != "" && !(code in seen) {
            seen[code] = 1
            print day "," chain "," store "," code "," price "," upd "," usd
        }'
}

# xml_promos FILE: one row per item in a promotion (only reward types 2, 3 and 10)
xml_promos() {
    zcat "$1" | sed -e '1s/^\xEF\xBB\xBF//' -e 's/\r$//' | awk '
        function val(s) { sub(/^[^>]*>/, "", s); sub(/<.*$/, "", s); gsub(/^ +| +$/, "", s); return s }
        BEGIN { print "q_item_code,promotion_id,group_id,reward_type,promo_price,discount_rate,min_qty,promo_start,promo_end,club_id,is_coupon" }
        /<Promotion>/ { pid = ""; start = ""; end = ""; club = ""; coupon = ""; gid = "" }
        /<PromotionID>/ { pid = val($0) }
        /<PromotionStartDateTime>/ { start = val($0) }
        /<PromotionEndDateTime>/ { end = val($0) }
        /<ClubID>/ { club = val($0); split(club, a, " - "); club = a[1] }
        /<AdditionalIsCoupon>/ { coupon = val($0) }
        /<GroupID>/ { gid = val($0) }
        /<PromotionItem>/ { code = ""; rt = ""; price = ""; rate = ""; minq = "" }
        /<ItemCode>/ { code = val($0) }
        /<RewardType>/ { rt = val($0) }
        /<MinQty>/ { minq = val($0) }
        /<DiscountRate>/ { rate = val($0) }
        /<DiscountedPrice>/ { price = val($0) }
        /<\/PromotionItem>/ && (rt + 0 == 2 || rt + 0 == 3 || rt + 0 == 10) {
            print code "," pid "," gid "," rt "," price "," rate "," minq "," start "," end "," club "," coupon
        }'
}

# one_file DIR SUFFIX: the file inside DIR whose name ends with SUFFIX
one_file() {
    find "$1" -name "*$2" | head -1
}

ROWS=()
n=0
while IFS= read -r tarfile; do
    day=$(basename "$(dirname "$tarfile")")
    d="$TMP/$n"
    mkdir -p "$d/raw"
    n=$((n + 1))
    tar -xf "$tarfile" -C "$d/raw"

    sp=$(one_file "$d/raw" -shufersal-price.xml.gz)
    so=$(one_file "$d/raw" -shufersal-promo.xml.gz)
    rp=$(one_file "$d/raw" -ramilevy-price.xml.gz)
    ro=$(one_file "$d/raw" -ramilevy-promo.xml.gz)
    boi=$(one_file "$d/raw" -boi-usdils.csv)
    if [ -z "$sp" ] || [ -z "$so" ] || [ -z "$rp" ] || [ -z "$ro" ] || [ -z "$boi" ]; then
        echo "normalise.sh: $tarfile is missing a file, skipping it" >&2
        continue
    fi

    # Bank of Israel: the latest rate up to the sample date
    usd=$(sed 's/\r$//' "$boi" | awk -F, -v d="$day" 'NR > 1 && $13 <= d && $13 > best { best = $13; v = $14 } END { print v }')

    xml_prices "$sp" shufersal "$day" "$usd" > "$d/price-shufersal.csv"
    xml_prices "$rp" ramilevy "$day" "$usd" > "$d/price-ramilevy.csv"
    xml_promos "$so" > "$d/promo-shufersal.csv"
    xml_promos "$ro" > "$d/promo-ramilevy.csv"

    # barcodes that appear in both branches
    comm -12 <(xan select item_code "$d/price-shufersal.csv" | tail -n +2 | sort -u) \
             <(xan select item_code "$d/price-ramilevy.csv" | tail -n +2 | sort -u) > "$d/shared.txt"
    { echo shared_code; cat "$d/shared.txt"; } > "$d/shared.csv"

    for chain in shufersal ramilevy; do
        # keep the shared items, then add their promotions (an item without a promotion
        # stays as one row with empty promotion columns)
        xan join item_code "$d/price-$chain.csv" shared_code "$d/shared.csv" \
            | xan select sample_date,chain,store_id,item_code,regular_price,price_update_time,usd_ils \
            > "$d/shared-$chain.csv"
        xan join --left item_code "$d/shared-$chain.csv" q_item_code "$d/promo-$chain.csv" \
            | xan select "$HEADER" > "$d/rows-$chain.csv"
        ROWS+=("$d/rows-$chain.csv")
    done
done < <(find raw -name '*.tar' | sort)

if [ ${#ROWS[@]} -gt 0 ]; then
    xan cat rows "${ROWS[@]}" > "$TMP/all.csv"
else
    echo "$HEADER" > "$TMP/all.csv"
fi

# The chains publish Israel time, the dataset is in UTC. Convert every different
# time once, with one call to date (it knows the summer/winter time changes).
awk -F, 'NR > 1 { print $6; print $13; print $14 }' "$TMP/all.csv" \
    | sed -n 's/^\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\)T\([0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}\).*/\1 \2/p' \
    | sort -u > "$TMP/local.txt"
sed 's/^/TZ="Asia\/Jerusalem" /' "$TMP/local.txt" | date -u -f - +%Y-%m-%dT%H:%MZ > "$TMP/utc.txt"
if [ "$(wc -l < "$TMP/local.txt")" != "$(wc -l < "$TMP/utc.txt")" ]; then
    echo "normalise.sh: could not convert all times to UTC" >&2
    exit 1
fi
paste "$TMP/local.txt" "$TMP/utc.txt" > "$TMP/times.tsv"

{
    echo "$HEADER"
    awk -F, -v OFS=, '
        function conv(t,   key) {
            if (t !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) return t
            key = substr(t, 1, 10) " " substr(t, 12, 8)
            return map[key]
        }
        FILENAME ~ /times.tsv$/ { split($0, a, "\t"); map[a[1]] = a[2]; next }
        FNR == 1 { next }
        { $6 = conv($6); $13 = conv($13); $14 = conv($14); print }
    ' "$TMP/times.tsv" "$TMP/all.csv" | sort -u
} > "$OUT.part"
mv "$OUT.part" "$OUT"
echo "normalise.sh: wrote $OUT ($(($(wc -l < "$OUT") - 1)) rows)"
