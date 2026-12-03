#!/usr/bin/env bash
set -euo pipefail

FOLDER_ID="1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx"
STAGING_DIR="/Users/m1/Documents/EITS-upload-staging"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_PATH="$STAGING_DIR/UPLOAD_MANIFEST.json"
if [[ ! -f "$MANIFEST_PATH" && -f "$SCRIPT_DIR/UPLOAD_MANIFEST.json" ]]; then
  MANIFEST_PATH="$SCRIPT_DIR/UPLOAD_MANIFEST.json"
fi
GDRIVE_SETUP_SCRIPT="/Users/m1/.gemini/config/plugins/gdrive/skills/gdrive/scripts/gdrive"

WITHOUT_CCPD2019=0
for arg in "$@"; do
  case "$arg" in
    --without-ccpd2019) WITHOUT_CCPD2019=1 ;;
    -h|--help)
      echo "Usage: $0 [--without-ccpd2019]"
      echo "  --without-ccpd2019  Skip 10_ccpd2019_used_subset_clean.tar (~8.4 GB) to upload smaller packages first (~7.1 GB)."
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ ! -f "$MANIFEST_PATH" ]]; then
  echo "ERROR: UPLOAD_MANIFEST.json not found at $MANIFEST_PATH" >&2
  exit 1
fi

if [[ -x "$GDRIVE_SETUP_SCRIPT" ]]; then
  "$GDRIVE_SETUP_SCRIPT" --version >/dev/null 2>&1 || true
fi

if ! command -v gdrive >/dev/null 2>&1; then
  echo "ERROR: 'gdrive' CLI is not on PATH. Run this script inside an Antigravity session with Google Drive plugin enabled." >&2
  exit 1
fi

echo "Checking Drive folder $FOLDER_ID..."
gdrive readonly info "$FOLDER_ID" >/dev/null

list_remote_json() {
  gdrive readonly ls "$FOLDER_ID" --max 200 --json
}

REMOTE_JSON="$(list_remote_json)"

# Emit lines: name<TAB>bytes
PKG_LINES="$(python3 - "$MANIFEST_PATH" "$WITHOUT_CCPD2019" <<'PY'
import json, sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
skip_ccpd19 = sys.argv[2] == "1"
pkgs = sorted(manifest["packages"], key=lambda p: p["bytes"])
for p in pkgs:
    if skip_ccpd19 and p["name"] == "10_ccpd2019_used_subset_clean.tar":
        continue
    print(f"{p['name']}\t{p['bytes']}")
PY
)"

while IFS=$'\t' read -r PKG_NAME EXPECTED_BYTES; do
  [[ -z "$PKG_NAME" ]] && continue
  PKG_PATH="$STAGING_DIR/$PKG_NAME"

  STATUS="$(python3 - "$PKG_NAME" "$EXPECTED_BYTES" "$REMOTE_JSON" <<'PY'
import json, sys
name, exp, items = sys.argv[1], int(sys.argv[2]), json.loads(sys.argv[3])
matches = [x for x in items if x.get("name") == name]
if not matches:
    print("MISSING")
elif any(int(x.get("size", -1)) == exp for x in matches):
    print("OK")
else:
    sizes = [x.get("size") for x in matches]
    print(f"MISMATCH:{sizes}")
PY
)"

  if [[ "$STATUS" == "OK" ]]; then
    echo "[SKIP] $PKG_NAME đã có trên Drive và khớp kích thước ($EXPECTED_BYTES B)"
    continue
  elif [[ "$STATUS" == MISMATCH:* ]]; then
    echo "ERROR: $PKG_NAME đã tồn tại trên Drive nhưng lệch kích thước ($STATUS, kỳ vọng $EXPECTED_BYTES B). Kiểm tra thủ công trước khi upload lại." >&2
    exit 1
  fi

  if [[ ! -f "$PKG_PATH" ]]; then
    echo "ERROR: Thiếu file staging local: $PKG_PATH" >&2
    exit 1
  fi

  LOCAL_BYTES="$(wc -c < "$PKG_PATH" | tr -d ' ')"
  if [[ "$LOCAL_BYTES" != "$EXPECTED_BYTES" ]]; then
    echo "ERROR: File local $PKG_PATH có $LOCAL_BYTES B, khác manifest $EXPECTED_BYTES B." >&2
    exit 1
  fi

  echo "[UPLOAD] $PKG_NAME ($EXPECTED_BYTES B) -> folder $FOLDER_ID..."
  UPLOAD_OUT="$(gdrive mutate upload "$PKG_PATH" --parent "$FOLDER_ID" --json)"
  echo "  $UPLOAD_OUT"

  REMOTE_JSON="$(list_remote_json)"
  VERIFY="$(python3 - "$PKG_NAME" "$EXPECTED_BYTES" "$REMOTE_JSON" <<'PY'
import json, sys
name, exp, items = sys.argv[1], int(sys.argv[2]), json.loads(sys.argv[3])
matches = [x for x in items if x.get("name") == name]
if any(int(x.get("size", -1)) == exp for x in matches):
    print("OK")
else:
    print(f"FAIL:{matches}")
PY
)"

  if [[ "$VERIFY" != "OK" ]]; then
    echo "ERROR: Xác minh sau upload thất bại cho $PKG_NAME ($VERIFY, kỳ vọng $EXPECTED_BYTES B)." >&2
    exit 1
  fi
  echo "[VERIFIED] $PKG_NAME khớp $EXPECTED_BYTES B trên Drive."
done <<< "$PKG_LINES"

echo "Hoàn tất lượt upload. Chạy ./clean_local_after_upload.sh để kiểm tra tổng thể trước khi dọn máy."
