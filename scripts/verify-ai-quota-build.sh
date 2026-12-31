#!/bin/zsh
set -euo pipefail

APP_DIR="${1:?usage: verify-ai-quota-build.sh /path/to/GoodBar.app /path/to/GoodBar.zip /path/to/GoodBar.zip.sha256 arm64|x86_64}"
ZIP_PATH="${2:?missing ZIP path}"
CHECKSUM_PATH="${3:?missing checksum path}"
ARCH="${4:?missing architecture}"
[[ "$ARCH" == arm64 || "$ARCH" == x86_64 ]] || { print -u2 "FAIL: unsupported architecture: $ARCH"; exit 64; }
[[ -d "$APP_DIR" && -f "$ZIP_PATH" && -f "$CHECKSUM_PATH" ]] || { print -u2 "FAIL: app, ZIP, or checksum is missing"; exit 1; }

/bin/zsh "${0:A:h}/validate-build.sh" "$APP_DIR" "$ARCH"
(
    cd "${ZIP_PATH:h}"
    /usr/bin/shasum -a 256 -c "${CHECKSUM_PATH:t}"
)
/usr/bin/unzip -t "$ZIP_PATH"

TASK_VERIFY_DIR=$(/usr/bin/mktemp -d /private/tmp/GoodBar-ai-quota-package-check.XXXXXX)
trap '/bin/rm -rf -- "$TASK_VERIFY_DIR"' EXIT
/usr/bin/ditto -x -k "$ZIP_PATH" "$TASK_VERIFY_DIR"
EXTRACTED_APP="$TASK_VERIFY_DIR/${APP_DIR:t}"
[[ -x "$EXTRACTED_APP/Contents/MacOS/GoodBar" ]] || { print -u2 "FAIL: extracted main executable is missing"; exit 1; }
/usr/bin/codesign --verify --deep --strict "$EXTRACTED_APP"
/usr/bin/cmp "$APP_DIR/Contents/MacOS/GoodBar" "$EXTRACTED_APP/Contents/MacOS/GoodBar"
print "PASS: extracted main executable matches the built app byte for byte"

for marker in "额度…" "5 小时" "7 天" "AI 额度面板" "/v1/magpie/quotas/cards" "/v1/magpie/quotas/refresh" "magpie.statusBarAccountSelection" "magpie.refreshAll"; do
    LC_ALL=C /usr/bin/grep -aF -q "$marker" "$EXTRACTED_APP/Contents/MacOS/GoodBar" \
        || { print -u2 "FAIL: packaged main executable is missing expected quota feature marker: $marker"; exit 1; }
done
print "PASS: packaged executable contains the direct quota menu, paired windows, Magpie transport, and account controls"
