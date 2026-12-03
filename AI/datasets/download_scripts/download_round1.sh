#!/bin/bash
# Tải đợt 1: DhakaAI (CC0), tệp nhỏ của HELMET (CC BY 4.0), CCPD2020 (MIT). Mỗi dataset một thư mục riêng.
R=/Users/m1/Documents/EITS-public-datasets
get() { # url out
  local url="$1" out="$2" t0=$(date +%s)
  echo "[$(date '+%H:%M:%S')] start $out"
  curl -L --fail --retry 5 --retry-delay 5 -C - -sS -o "$out" "$url"
  local rc=$? sz=$(stat -f %z "$out" 2>/dev/null || /usr/bin/stat -f %z "$out")
  echo "[$(date '+%H:%M:%S')] done rc=$rc bytes=$sz seconds=$(( $(date +%s) - t0 )) $out"
}
get 'https://osf.io/download/pvecy/' "$R/helmet_myanmar_osf/Readme.txt"
get 'https://osf.io/download/buh57/' "$R/helmet_myanmar_osf/annotation.zip"
get 'https://osf.io/download/q7rmb/' "$R/helmet_myanmar_osf/data_split.csv"
get 'https://dataverse.harvard.edu/api/access/datafile/4080443' "$R/dhakaai/test1.rar"
get 'https://dataverse.harvard.edu/api/access/datafile/4080444' "$R/dhakaai/train.rar"
get 'https://drive.usercontent.google.com/download?id=1m8w1kFxnCEiqz_-t2vTcgrgqNIv986PR&export=download&confirm=t' "$R/ccpd/CCPD2020.download"
echo "[$(date '+%H:%M:%S')] ROUND1 DONE"
