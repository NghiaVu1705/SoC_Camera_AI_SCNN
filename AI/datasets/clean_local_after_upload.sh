#!/usr/bin/env bash
set -euo pipefail

FOLDER_ID="1V9R8GfWYUHtXU9jLgEYORG3qJTfcF6dx"
STAGING_DIR="/Users/m1/Documents/EITS-upload-staging"
DATASETS_DIR="/Users/m1/Documents/EITS-public-datasets"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_PATH="$STAGING_DIR/UPLOAD_MANIFEST.json"
if [[ ! -f "$MANIFEST_PATH" && -f "$SCRIPT_DIR/UPLOAD_MANIFEST.json" ]]; then
  MANIFEST_PATH="$SCRIPT_DIR/UPLOAD_MANIFEST.json"
fi
GDRIVE_SETUP_SCRIPT="/Users/m1/.gemini/config/plugins/gdrive/skills/gdrive/scripts/gdrive"

CONFIRM=0
for arg in "$@"; do
  case "$arg" in
    --confirm) CONFIRM=1 ;;
    -h|--help)
      echo "Usage: $0 [--confirm]"
      echo "  Without --confirm: verify all manifest packages on Google Drive and list directories to be deleted."
      echo "  With --confirm:    delete $STAGING_DIR and $DATASETS_DIR ONLY if 100% of packages match on Drive."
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

REMOTE_JSON="$(gdrive readonly ls "$FOLDER_ID" --max 200 --json)"

set +e
python3 - "$MANIFEST_PATH" "$REMOTE_JSON" <<'PY'
import json, sys

manifest = json.load(open(sys.argv[1], encoding="utf-8"))
remote_items = json.loads(sys.argv[2])
by_name = {}
for item in remote_items:
    by_name.setdefault(item.get("name"), []).append(int(item.get("size", -1)))

all_ok = True
for p in manifest["packages"]:
    name = p["name"]
    exp = int(p["bytes"])
    sizes = by_name.get(name, [])
    if exp in sizes:
        print(f"[OK]      {name} ({exp} B)")
    elif sizes:
        print(f"[MISMATCH] {name}: Drive={sizes}, expected={exp} B")
        all_ok = False
    else:
        print(f"[MISSING] {name} (expected {exp} B)")
        all_ok = False

if not all_ok:
    print("\nCHƯA ĐỦ ĐIỀU KIỆN XÓA: một hoặc nhiều gói chưa có trên Drive hoặc lệch kích thước.")
    sys.exit(1)
print("\nTẤT CẢ gói trong UPLOAD_MANIFEST.json đã có trên Drive và khớp 100% kích thước.")
PY
CHECK_RC=$?
set -e

if [[ $CHECK_RC -ne 0 ]]; then
  echo "Dừng an toàn — KHÔNG xóa file nào trên máy." >&2
  exit 1
fi

echo
echo "Các thư mục local có thể xóa:"
for d in "$STAGING_DIR" "$DATASETS_DIR"; do
  if [[ -d "$d" ]]; then
    du -sh "$d"
  else
    echo "  (không tồn tại) $d"
  fi
done

if [[ $CONFIRM -ne 1 ]]; then
  echo
  echo "Chế độ kiểm tra an toàn (chưa truyền --confirm). Để xóa vĩnh viễn các thư mục trên, chạy:"
  echo "  $0 --confirm"
  exit 0
fi

echo
echo "Đang xóa $STAGING_DIR và $DATASETS_DIR..."
[[ -n "$STAGING_DIR" && -d "$STAGING_DIR" ]] && rm -rf -- "$STAGING_DIR"
[[ -n "$DATASETS_DIR" && -d "$DATASETS_DIR" ]] && rm -rf -- "$DATASETS_DIR"
echo "Đã dọn sạch local thành công."
