#!/bin/sh
# Xcode Cloud post-clone hook: configure personal TestFlight bundle ID, team, and numeric build number
# without altering tracked upstream project settings.
set -euo pipefail

REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
PBXPROJ="$REPO_ROOT/VoidLink.xcodeproj/project.pbxproj"

# Ensure submodules are populated
if [ -f "$REPO_ROOT/.gitmodules" ]; then
  git -C "$REPO_ROOT" submodule update --init --recursive
fi

BUILD_NUM="$((10 + ${CI_BUILD_NUMBER:-1}))"
echo "Xcode Cloud: configuring com.alavy96.voidlink v1.0.0 ($BUILD_NUM)"

sed -i '' \
  -e 's/PRODUCT_BUNDLE_IDENTIFIER = com\.voidlink\.tf\.iOS;/PRODUCT_BUNDLE_IDENTIFIER = com.alavy96.voidlink;/g' \
  -e 's/PRODUCT_BUNDLE_IDENTIFIER = com\.voidlink\.tf\.debug10\.iOS;/PRODUCT_BUNDLE_IDENTIFIER = com.alavy96.voidlink;/g' \
  -e 's/DEVELOPMENT_TEAM = FRL23UV4N9;/DEVELOPMENT_TEAM = 5T3LJH68H8;/g' \
  -e 's/MARKETING_VERSION = 0\.0\.1;/MARKETING_VERSION = 1.0.0;/g' \
  -e "s/CURRENT_PROJECT_VERSION = x;/CURRENT_PROJECT_VERSION = ${BUILD_NUM};/g" \
  "$PBXPROJ"

if [ -f "$REPO_ROOT/setup-deps.py" ]; then
  python3 "$REPO_ROOT/setup-deps.py"
fi
