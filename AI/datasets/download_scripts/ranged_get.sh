#!/bin/bash
# Parallel ranged download of one URL into <out>; verifies the size (and MD5 against a non-multipart S3 ETag if given).
# usage: ranged_get.sh <url> <out> <parts> [expected_md5]
set -u
URL=$1; OUT=$2; PARTS=$3; MD5=${4:-}
SIZE=$(curl -sIL "$URL" | tr -d '\r' | awk 'tolower($1)=="content-length:"{print $2}' | tail -1)   # size after redirects
[ -n "$SIZE" ] || { echo "no size"; exit 2; }
DIR=$(mktemp -d "${OUT}.parts.XXXX")
CHUNK=$(( (SIZE + PARTS - 1) / PARTS ))
t0=$(date +%s)
for i in $(seq 0 $((PARTS - 1))); do
  START=$(( i * CHUNK )); END=$(( START + CHUNK - 1 )); [ $END -ge $SIZE ] && END=$(( SIZE - 1 ))
  ( for attempt in 1 2 3 4 5; do
      curl -sS -L --fail -r "$START-$END" -o "$DIR/$(printf %04d $i)" "$URL" && \
      [ "$(stat -f %z "$DIR/$(printf %04d $i)" 2>/dev/null || /usr/bin/stat -f %z "$DIR/$(printf %04d $i)")" = "$(( END - START + 1 ))" ] && break
      sleep 3
    done ) &
done
wait
cat "$DIR"/* > "$OUT.tmp"
GOT=$(/usr/bin/stat -f %z "$OUT.tmp")
[ "$GOT" = "$SIZE" ] || { echo "size mismatch $GOT != $SIZE"; exit 3; }
if [ -n "$MD5" ]; then
  [ "$(md5 -q "$OUT.tmp")" = "$MD5" ] || { echo "md5 mismatch"; exit 4; }
fi
mv "$OUT.tmp" "$OUT"; rm -rf "$DIR"
echo "ok $OUT bytes=$SIZE seconds=$(( $(date +%s) - t0 ))"
