#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCHEME="noTunes"
APP_NAME="noTunes"

VERSION=$(
  PKG_ROOT="$ROOT" python3 - <<'PY'
from pathlib import Path
import os, re, sys

root = Path(os.environ["PKG_ROOT"])
cfg = root / "Config" / "Version.xcconfig"
if cfg.is_file():
    m = re.search(r"^MARKETING_VERSION\s*=\s*(\S+)", cfg.read_text(), re.M)
    if m:
        print(m.group(1).strip())
        sys.exit(0)
for pbx in root.glob("*.xcodeproj/project.pbxproj"):
    m = re.search(r"MARKETING_VERSION\s*=\s*([^;]+);", pbx.read_text())
    if m:
        print(m.group(1).strip().strip('"'))
        sys.exit(0)
sys.exit("error: MARKETING_VERSION not found in Config/Version.xcconfig or project.pbxproj")
PY
)
BUILD=$(
  PKG_ROOT="$ROOT" python3 - <<'PY'
from pathlib import Path
import os, re, sys

root = Path(os.environ["PKG_ROOT"])
cfg = root / "Config" / "Version.xcconfig"
if cfg.is_file():
    m = re.search(r"^CURRENT_PROJECT_VERSION\s*=\s*(\S+)", cfg.read_text(), re.M)
    if m:
        print(m.group(1).strip())
        sys.exit(0)
for pbx in root.glob("*.xcodeproj/project.pbxproj"):
    m = re.search(r"CURRENT_PROJECT_VERSION\s*=\s*([^;]+);", pbx.read_text())
    if m:
        print(m.group(1).strip().strip('"'))
        sys.exit(0)
print("1")
PY
)

# Usage: ./scripts/package.sh [universal|arm|intel] [--app-only]
# Default: arm（只打 DMG 到 installers/；intel / universal 需显式指定）
# --app-only：只发布 .app 到 installers/，不打 DMG
APP_ONLY=0
REQUESTED="arm"
for arg in "$@"; do
  case "$arg" in
    --app-only) APP_ONLY=1 ;;
    universal|arm|intel) REQUESTED="$arg" ;;
    *)
      echo "Usage: $0 [universal|arm|intel] [--app-only]" >&2
      exit 1
      ;;
  esac
done

section() {
  echo
  echo "======== $* ========"
  echo
}

print_build_result() {
  local out_dir="$1"
  local artifact="$2"
  echo
  echo "产物目录：${out_dir}"
  echo "可执行文件：${artifact}"
  echo
}

archs_for_label() {
  case "$1" in
    arm) echo "arm64" ;;
    intel) echo "x86_64" ;;
    universal) echo "arm64 x86_64" ;;
  esac
}

expected_archs_for_label() {
  case "$1" in
    arm) echo "arm64" ;;
    intel) echo "x86_64" ;;
    universal) echo "x86_64 arm64" ;;
  esac
}

package_one() {
  local label="$1"
  local archs
  archs="$(archs_for_label "$label")"
  local derived="build/ReleaseDerivedData-${label}"
  local stage="build/dmg-staging-${label}"
  local STEPS=2
  if [[ "${APP_ONLY:-0}" -eq 1 ]]; then
    STEPS=1
  fi
  local STEP=0

  next_section() {
    STEP=$((STEP + 1))
    section "[$STEP/$STEPS] $*"
  }

  next_section "xcodebuild Release ${label}"
  rm -rf "$derived" "$stage"

  xcodebuild \
    -scheme "$SCHEME" \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$derived" \
    ARCHS="$archs" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_ALLOWED=YES \
    build

  local app="$derived/Build/Products/Release/${APP_NAME}.app"
  test -d "$app"

  local binary
  binary="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
  local actual
  actual="$(lipo -archs "$app/Contents/MacOS/$binary" | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ *$//')"
  local expected
  expected="$(expected_archs_for_label "$label" | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ *$//')"
  if [[ "$actual" != "$expected" ]]; then
    echo "error: expected arches [$expected], got [$actual]" >&2
    exit 1
  fi

  mkdir -p installers

  if [[ "${APP_ONLY:-0}" -eq 1 ]]; then
    rm -rf "installers/${APP_NAME}.app"
    ditto "$app" "installers/${APP_NAME}.app"
    print_build_result "$ROOT/installers" "$ROOT/installers/${APP_NAME}.app"
    return
  fi

  next_section "create dmg ${label}"
  mkdir -p "$stage"
  ditto "$app" "$stage/${APP_NAME}.app"
  ln -sf /Applications "$stage/Applications"

  local dmg_path="installers/${APP_NAME}-${VERSION}-${label}.dmg"
  rm -f "$dmg_path"
  diskutil image create from \
    --format UDZO \
    --volumeName "${APP_NAME} ${VERSION} (${label})" \
    "$stage" \
    "$ROOT/$dmg_path"

  rm -rf "$stage"

  local artifact="$ROOT/$dmg_path"
  if [[ ! -f "$artifact" ]]; then
    echo "DMG not found: $artifact" >&2
    exit 1
  fi
  print_build_result "$ROOT/installers" "$artifact"
}

mkdir -p installers
# Drop legacy arch suffixes from earlier script versions
rm -f installers/${APP_NAME}-*-arm64.dmg installers/${APP_NAME}-*-x86_64.dmg

package_one "$REQUESTED"
