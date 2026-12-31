#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP_BUNDLE="${1:?usage: verify-magpie-quota-live.sh /path/to/candidate/GoodBar.app}"
TASK_BUILD_DIR="${TASK_BUILD_DIR:?set TASK_BUILD_DIR to a new /private/tmp directory}"
TASK_MODULE_CACHE="${TASK_MODULE_CACHE:-$TASK_BUILD_DIR/module-cache}"
[[ -x "$APP_BUNDLE/Contents/MacOS/GoodBar" ]] || { print -u2 "FAIL: candidate executable is missing"; exit 64; }
case "$TASK_BUILD_DIR" in /private/tmp/*|/private/var/folders/*/T/*) ;; *) print -u2 "FAIL: live gate scratch must be temporary"; exit 2 ;; esac
mkdir -p "$TASK_BUILD_DIR" "$TASK_MODULE_CACHE"
. "$ROOT/scripts/test-architecture.zsh"

/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"
for marker in "/v1/magpie/quotas/cards" "/v1/magpie/quotas/refresh" "magpie.statusBarAccountSelection" "magpie.refreshAll"; do
    LC_ALL=C /usr/bin/grep -aF -q "$marker" "$APP_BUNDLE/Contents/MacOS/GoodBar" \
        || { print -u2 "FAIL: candidate is missing a required Magpie quota feature"; exit 1; }
done

swiftc -parse-as-library -module-cache-path "$TASK_MODULE_CACHE" -target "$TARGET_TRIPLE" \
    Sources/TouchBarLearning/AIToolsModels.swift \
    Sources/TouchBarLearning/MagpieCodexQuotaClient.swift \
    Tests/MagpieQuotaLivePrivacyCheck.swift \
    -o "$TASK_BUILD_DIR/MagpieQuotaLivePrivacyCheck"
"$TASK_BUILD_DIR/MagpieQuotaLivePrivacyCheck"
print "candidate_signature_verified=true"
print "candidate_magpie_contract_embedded=true"
