#!/bin/bash
# collect.sh - download one sample of every project source and save it as
# raw/YYYY-mm-dd/HHMM.tar (UTC), as described in SOURCE.md.
# Run from anywhere: the script moves to the project root (one level above bin/).
#
# Every download goes through get(), which:
#   - retries a few times with a pause when the server does not answer (--retry, --retry-delay)
#   - stops a download that takes too long (--max-time)
#   - sends a User-Agent that says who we are (--user-agent)
#   - accepts the answer only if the HTTP response code is 200
# Files are first saved in a temp folder outside raw/, checked (not empty,
# right format), and only then moved with mv into raw/YYYY-mm-dd/.

set -euo pipefail
cd "$(dirname "$0")/.."

DAY=$(date -u +%Y-%m-%d)
HHMM=$(date -u +%H%M)
OUT="raw/$DAY/$HHMM.tar"
UA="fit-project/1.0 (Ori Mor; ori.mor01@post.runi.ac.il; +https://github.com/alaninevo-gif/fit-project) curl"

if [ -e "$OUT" ]; then
    echo "collect.sh: $OUT already exists, nothing to do" >&2
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# get FILE URL [more curl options...]
# Saves the answer in FILE and fails unless the server answered with code 200.
get() {
    local file=$1 url=$2 code
    shift 2
    code=$(curl -s --retry 5 --retry-delay 10 --max-time 60 --user-agent "$UA" \
        -o "$file" -w '%{http_code}' "$@" "$url") || code="000"
    if [ "$code" != "200" ]; then
        echo "collect.sh: got HTTP $code from $url" >&2
        return 1
    fi
}

# check_gz FILE: not empty, valid gzip, and holds XML
check_gz() {
    [ -s "$1" ] || { echo "collect.sh: $(basename "$1") is empty" >&2; return 1; }
    gzip -t "$1" 2>/dev/null || { echo "collect.sh: $(basename "$1") is not valid gzip" >&2; return 1; }
    # Read only the start of the file. "|| true" is needed because of pipefail:
    # head stops reading early and zcat then exits with SIGPIPE.
    # tr removes NUL and BOM bytes, so UTF-16 and UTF-8-with-BOM files are checked too.
    local start
    start=$( { zcat "$1" 2>/dev/null || true; } | head -c 4000 | tr -d '\000\357\273\277\376\377' )
    if ! grep -aqiE '<\?xml|<root|<prices|<promos' <<< "$start"; then
        echo "collect.sh: $(basename "$1") is not XML, it starts with:" >&2
        { zcat "$1" 2>/dev/null || true; } | head -c 120 | od -c | head -4 >&2
        return 1
    fi
}

# 1A + 1B: Shufersal branch 113. The list page holds a signed link that
# expires after ~30 minutes, so we read the link and download right away.
shufersal() {   # $1 = catID (2 = PriceFull, 4 = PromoFull), $2 = output file
    local link
    get "$TMP/list-$1.html" "https://prices.shufersal.co.il/FileObject/UpdateCategory?catID=$1&storeId=113" || return 1
    link=$(grep -o 'https://pricesprodpublic[^"]*' "$TMP/list-$1.html" | head -1 | sed 's/&amp;/\&/g')
    [ -n "$link" ] || { echo "collect.sh: no Shufersal link for catID=$1" >&2; return 1; }
    get "$TMP/$2" "$link"
}
shufersal 2 "$HHMM-shufersal-price.xml.gz"
shufersal 4 "$HHMM-shufersal-promo.xml.gz"

# 1C + 1D: Rami Levy branch 043 on the PublishedPrices portal
# (public user name RamiLevi, empty password; nothing secret is stored).
PORTAL="https://url.publishedprices.co.il"
JAR="$TMP/cookies.txt"
token() { grep -o 'name="csrftoken" content="[^"]*"' "$1" | head -1 | cut -d'"' -f4; }

get "$TMP/login.html" "$PORTAL/login" -c "$JAR" -b "$JAR"
T=$(token "$TMP/login.html")
# A good login answers with a redirect (302), so this one call checks the code by itself
code=$(curl -s --retry 5 --retry-delay 10 --max-time 60 --user-agent "$UA" \
    -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' \
    --data-urlencode "username=RamiLevi" --data-urlencode "password=" \
    --data-urlencode "csrftoken=$T" "$PORTAL/login/user") || code="000"
case "$code" in 200|302) ;; *) echo "collect.sh: Rami Levy login failed (HTTP $code)" >&2; exit 1 ;; esac
get "$TMP/files.html" "$PORTAL/file" -c "$JAR" -b "$JAR"
T=$(token "$TMP/files.html")

ramilevy() {    # $1 = PriceFull or PromoFull, $2 = output file
    local name
    get "$TMP/dir-$1.json" "$PORTAL/file/json/dir" -c "$JAR" -b "$JAR" \
        --data-urlencode "csrftoken=$T" --data-urlencode "cd=/" \
        --data-urlencode "sSearch=$1""7290058140886-001-043-" \
        --data-urlencode "iDisplayLength=100000" || return 1
    name=$(jq -r '.aaData[] | (.fname // .name)' "$TMP/dir-$1.json" \
        | grep "^$1""7290058140886-001-043-.*\.gz$" | sort | tail -1)
    [ -n "$name" ] || { echo "collect.sh: no Rami Levy $1 file found" >&2; return 1; }
    get "$TMP/$2" "$PORTAL/file/d/$name" -c "$JAR" -b "$JAR"
}
ramilevy PriceFull "$HHMM-ramilevy-price.xml.gz"
ramilevy PromoFull "$HHMM-ramilevy-promo.xml.gz"

# 1E: Bank of Israel USD/ILS rate, last 7 days (covers weekends and holidays)
START=$(date -u -d '7 days ago' +%Y-%m-%d)
get "$TMP/$HHMM-boi-usdils.csv" \
    "https://edge.boi.gov.il/FusionEdgeServer/sdmx/v2/data/dataflow/BOI.STATISTICS/EXR/1.0/RER_USD_ILS?startPeriod=$START&endPeriod=$DAY&format=csv"

# Check every file before it goes near raw/
for f in "$TMP"/*.xml.gz; do
    check_gz "$f" || exit 1
done
CSV="$TMP/$HHMM-boi-usdils.csv"
[ -s "$CSV" ] || { echo "collect.sh: Bank of Israel answer is empty" >&2; exit 1; }
grep -q RER_USD_ILS "$CSV" || { echo "collect.sh: Bank of Israel answer has no USD/ILS rate" >&2; exit 1; }
[ "$(wc -l < "$CSV")" -ge 2 ] || { echo "collect.sh: Bank of Israel answer has no data rows" >&2; exit 1; }

# All checks passed: pack the five files outside raw/, then move the archive in
tar -cf "$TMP/sample.tar" -C "$TMP" \
    "$HHMM-shufersal-price.xml.gz" "$HHMM-shufersal-promo.xml.gz" \
    "$HHMM-ramilevy-price.xml.gz" "$HHMM-ramilevy-promo.xml.gz" "$HHMM-boi-usdils.csv"
tar -tf "$TMP/sample.tar" > /dev/null || { echo "collect.sh: tar archive is broken" >&2; exit 1; }
mkdir -p "raw/$DAY"
mv "$TMP/sample.tar" "$OUT.part"
mv "$OUT.part" "$OUT"
echo "collect.sh: saved $OUT ($(du -h "$OUT" | cut -f1))"
