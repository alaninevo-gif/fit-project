#!/bin/bash
# collect.sh - download one sample of every project source and save it as
# raw/YYYY-mm-dd/HHMM.tar (UTC), as described in SOURCE.md.
# Run from anywhere: the script moves to the project root (one level above bin/).
# The archive is built in a temp folder and moved into raw/ only when every
# download worked, so raw/ never holds a partial sample.

set -euo pipefail
cd "$(dirname "$0")/.."

DAY=$(date -u +%Y-%m-%d)
HHMM=$(date -u +%H%M)
OUT="raw/$DAY/$HHMM.tar"
UA="fit-project-collector (university course project)"

if [ -e "$OUT" ]; then
    echo "collect.sh: $OUT already exists, nothing to do" >&2
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 1A + 1B: Shufersal branch 113. The list page holds a signed link that
# expires after ~30 minutes, so we read the link and download right away.
shufersal() {   # $1 = catID (2 = PriceFull, 4 = PromoFull), $2 = output file
    local link
    link=$(curl -s -A "$UA" "https://prices.shufersal.co.il/FileObject/UpdateCategory?catID=$1&storeId=113" \
        | grep -o 'https://pricesprodpublic[^"]*' | head -1 | sed 's/&amp;/\&/g')
    [ -n "$link" ] || { echo "collect.sh: no Shufersal link for catID=$1" >&2; return 1; }
    curl -s -A "$UA" "$link" > "$TMP/$2"
}
shufersal 2 "$HHMM-shufersal-price.xml.gz"
shufersal 4 "$HHMM-shufersal-promo.xml.gz"

# 1C + 1D: Rami Levy branch 043 on the PublishedPrices portal
# (public user name RamiLevi, empty password; nothing secret is stored).
PORTAL="https://url.publishedprices.co.il"
JAR="$TMP/cookies.txt"
token() { grep -o 'name="csrftoken" content="[^"]*"' | head -1 | cut -d'"' -f4; }

T=$(curl -s -A "$UA" -c "$JAR" -b "$JAR" "$PORTAL/login" | token)
curl -s -A "$UA" -c "$JAR" -b "$JAR" -o /dev/null \
    --data-urlencode "username=RamiLevi" --data-urlencode "password=" \
    --data-urlencode "csrftoken=$T" "$PORTAL/login/user"
T=$(curl -s -A "$UA" -c "$JAR" -b "$JAR" "$PORTAL/file" | token)

ramilevy() {    # $1 = PriceFull or PromoFull, $2 = output file
    local name
    name=$(curl -s -A "$UA" -c "$JAR" -b "$JAR" \
        --data-urlencode "csrftoken=$T" --data-urlencode "cd=/" \
        --data-urlencode "sSearch=$1""7290058140886-001-043-" \
        --data-urlencode "iDisplayLength=100000" "$PORTAL/file/json/dir" \
        | jq -r '.aaData[] | (.fname // .name)' | grep "^$1""7290058140886-001-043-.*\.gz$" | sort | tail -1)
    [ -n "$name" ] || { echo "collect.sh: no Rami Levy $1 file found" >&2; return 1; }
    curl -s -A "$UA" -c "$JAR" -b "$JAR" "$PORTAL/file/d/$name" > "$TMP/$2"
}
ramilevy PriceFull "$HHMM-ramilevy-price.xml.gz"
ramilevy PromoFull "$HHMM-ramilevy-promo.xml.gz"

# 1E: Bank of Israel USD/ILS rate, last 7 days (covers weekends and holidays)
START=$(date -u -d '7 days ago' +%Y-%m-%d)
curl -s -A "$UA" "https://edge.boi.gov.il/FusionEdgeServer/sdmx/v2/data/dataflow/BOI.STATISTICS/EXR/1.0/RER_USD_ILS?startPeriod=$START&endPeriod=$DAY&format=csv" \
    > "$TMP/$HHMM-boi-usdils.csv"

# Check every file before saving: gz files must be valid gzip, the CSV must have the rate
for f in "$TMP"/*.xml.gz; do
    gzip -t "$f" 2>/dev/null || { echo "collect.sh: bad download $(basename "$f")" >&2; exit 1; }
done
grep -q RER_USD_ILS "$TMP/$HHMM-boi-usdils.csv" || { echo "collect.sh: bad Bank of Israel answer" >&2; exit 1; }

# Pack the five files and move the finished archive into place
mkdir -p "raw/$DAY"
tar -cf "$TMP/sample.tar" -C "$TMP" \
    "$HHMM-shufersal-price.xml.gz" "$HHMM-shufersal-promo.xml.gz" \
    "$HHMM-ramilevy-price.xml.gz" "$HHMM-ramilevy-promo.xml.gz" "$HHMM-boi-usdils.csv"
mv "$TMP/sample.tar" "$OUT.part"
mv "$OUT.part" "$OUT"
echo "collect.sh: saved $OUT ($(du -h "$OUT" | cut -f1))"
