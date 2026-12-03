#!/usr/bin/env bash
# Run on macOS with full Xcode installed. No Apple account or signing secret is used.
# Usage: bash scripts/build-ios.sh [all|test|package]
set -euo pipefail

MODE="${1:-all}"
case "$MODE" in
  all|test|package) ;;
  *) printf 'Usage: %s [all|test|package]\n' "$0" >&2; exit 2 ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT_DIR/UPCPocket.xcodeproj"
SCHEME="UPCPocket"
BUNDLE_IDENTIFIER="org.upcpocket.ios"
OUTPUT_DIR="$ROOT_DIR/build/ios"
DIAGNOSTICS_DIR="$OUTPUT_DIR/diagnostics"
IPA_DIR="$OUTPUT_DIR/ipa"
FIRST_BUILD_NUMBER="${FIRST_BUILD_NUMBER:-1}"
SECOND_BUILD_NUMBER="${SECOND_BUILD_NUMBER:-}"
SIMULATOR_DESTINATION="${SIMULATOR_DESTINATION:-platform=iOS Simulator,name=iPhone 16,OS=26.2}"

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Keep dispatch input out of shell commands, and use a CFBundleVersion-compatible range.
[[ "$FIRST_BUILD_NUMBER" =~ ^[1-9][0-9]{0,3}$ ]] || fail 'First build number must be an integer from 1 to 9999.'
BUILD_NUMBERS=("$FIRST_BUILD_NUMBER")
if [[ -n "$SECOND_BUILD_NUMBER" ]]; then
  [[ "$SECOND_BUILD_NUMBER" =~ ^[1-9][0-9]{0,3}$ ]] || fail 'Second build number must be an integer from 1 to 9999.'
  (( SECOND_BUILD_NUMBER > FIRST_BUILD_NUMBER )) || fail 'The second build number must be greater than the first.'
  BUILD_NUMBERS+=("$SECOND_BUILD_NUMBER")
fi
[[ "$(uname -s)" == Darwin ]] || fail 'This script needs macOS and full Xcode; use the iOS GitHub Actions workflow from Windows.'
[[ -f "$PROJECT/project.pbxproj" ]] || fail "Xcode project is missing: $PROJECT"

mkdir -p "$DIAGNOSTICS_DIR" "$IPA_DIR"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/upcpocket-ios.XXXXXX")"
trap 'rm -rf -- "$WORK_DIR"' EXIT
SIGNING_SETTINGS=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM=)

{
  sw_vers
  xcodebuild -version
  printf 'Device SDK: '
  xcrun --sdk iphoneos --show-sdk-version
  printf 'Simulator destination: %s\n' "$SIMULATOR_DESTINATION"
  printf 'Source revision: %s\n' "${GITHUB_SHA:-$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null || printf unknown)}"
} | tee "$DIAGNOSTICS_DIR/toolchain.txt"

if [[ "$MODE" == all || "$MODE" == test ]]; then
  xcrun swiftc "$ROOT_DIR/UPCPocket/SchoolTimetableProtocol.swift" \
    "$ROOT_DIR/scripts/check_timetable.swift" -o "$WORK_DIR/check-timetable"
  "$WORK_DIR/check-timetable" | tee "$DIAGNOSTICS_DIR/timetable-check.log"
  xcrun swiftc "$ROOT_DIR/UPCPocket/SchoolGrades.swift" \
    "$ROOT_DIR/scripts/check_grades.swift" -o "$WORK_DIR/check-grades"
  "$WORK_DIR/check-grades" | tee "$DIAGNOSTICS_DIR/grades-check.log"
  xcrun swiftc "$ROOT_DIR/UPCPocket/PocketFocusState.swift" \
    "$ROOT_DIR/scripts/check_focus.swift" -o "$WORK_DIR/check-focus"
  "$WORK_DIR/check-focus" | tee "$DIAGNOSTICS_DIR/focus-check.log"
  xcrun swiftc "$ROOT_DIR/UPCPocket/SchoolCardProtocol.swift" \
    "$ROOT_DIR/scripts/check_card.swift" -o "$WORK_DIR/check-card"
  "$WORK_DIR/check-card" | tee "$DIAGNOSTICS_DIR/card-check.log"
  xcrun swiftc "$ROOT_DIR/UPCPocket/CampusMapData.swift" \
    "$ROOT_DIR/scripts/check_campus_map.swift" -o "$WORK_DIR/check-map"
  "$WORK_DIR/check-map" "$ROOT_DIR/UPCPocket/Resources/campus_map.json" | tee "$DIAGNOSTICS_DIR/map-check.log"
  xcrun swiftc "$ROOT_DIR/UPCPocket/CampusSpacesProtocol.swift" \
    "$ROOT_DIR/scripts/check_spaces.swift" -o "$WORK_DIR/check-spaces"
  "$WORK_DIR/check-spaces" | tee "$DIAGNOSTICS_DIR/spaces-check.log"
  xcrun swiftc "$ROOT_DIR/UPCPocket/NativePowerProtocol.swift" \
    "$ROOT_DIR/scripts/check_power.swift" -o "$WORK_DIR/check-power"
  "$WORK_DIR/check-power" | tee "$DIAGNOSTICS_DIR/power-check.log"
  node "$ROOT_DIR/scripts/check_school_services.mjs" | tee "$DIAGNOSTICS_DIR/school-services-check.log"
  # Xcode validates this exact device/runtime rather than silently picking another OS.
  RESULT_BUNDLE="$DIAGNOSTICS_DIR/SimulatorTests-$(date -u +%Y%m%dT%H%M%SZ)-$$.xcresult"
  xcodebuild -project "$PROJECT" -scheme "$SCHEME" -showdestinations 2>&1 \
    | tee "$DIAGNOSTICS_DIR/simulator-destinations.txt"
  xcodebuild test \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Debug \
    -destination "$SIMULATOR_DESTINATION" -destination-timeout 120 \
    -derivedDataPath "$WORK_DIR/simulator" \
    -resultBundlePath "$RESULT_BUNDLE" \
    -parallel-testing-enabled NO \
    CURRENT_PROJECT_VERSION="$FIRST_BUILD_NUMBER" \
    "${SIGNING_SETTINGS[@]}" 2>&1 \
    | tee "$DIAGNOSTICS_DIR/simulator-test.log"
  xcrun xcresulttool export attachments --path "$RESULT_BUNDLE" \
    --output-path "$DIAGNOSTICS_DIR/simulator-attachments"
fi

if [[ "$MODE" == all || "$MODE" == package ]]; then
  for BUILD_NUMBER in "${BUILD_NUMBERS[@]}"; do
    DERIVED_DATA="$WORK_DIR/device-$BUILD_NUMBER"
    xcodebuild build \
      -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
      -sdk iphoneos -destination 'generic/platform=iOS' \
      -derivedDataPath "$DERIVED_DATA" \
      ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
      "${SIGNING_SETTINGS[@]}" 2>&1 \
      | tee "$DIAGNOSTICS_DIR/device-build-$BUILD_NUMBER.log"

    APP_PATH="$DERIVED_DATA/Build/Products/Release-iphoneos/UPCPocket.app"
    [[ -d "$APP_PATH" ]] || fail "Device app was not produced: $APP_PATH"
    [[ ! -e "$APP_PATH/embedded.mobileprovision" && ! -e "$APP_PATH/_CodeSignature" ]] \
      || fail 'Expected an unsigned app without a provisioning profile.'
    EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_PATH/Info.plist")"
    [[ "$(xcrun lipo -archs "$APP_PATH/$EXECUTABLE")" == arm64 ]] \
      || fail 'Device executable must contain only arm64.'
    xcrun vtool -show-build "$APP_PATH/$EXECUTABLE" \
      | tee "$DIAGNOSTICS_DIR/device-platform-$BUILD_NUMBER.txt"
    awk '$1 == "platform" && $2 == "IOS" { found = 1 } END { exit !found }' \
      "$DIAGNOSTICS_DIR/device-platform-$BUILD_NUMBER.txt" \
      || fail 'Executable is not built for iOS devices.'

    WIDGET_PATH="$APP_PATH/PlugIns/PocketWidgets.appex"
    [[ -d "$WIDGET_PATH" && ! -e "$WIDGET_PATH/embedded.mobileprovision" ]] \
      || fail 'Missing unprovisioned PocketWidgets extension.'
    WIDGET_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$WIDGET_PATH/Info.plist")"
    [[ "$(xcrun lipo -archs "$WIDGET_PATH/$WIDGET_EXECUTABLE")" == arm64 ]] \
      || fail 'Widget executable must contain only arm64.'

    python3 - "$APP_PATH/Info.plist" "$BUILD_NUMBER" "$BUNDLE_IDENTIFIER" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as source:
    info = plistlib.load(source)
expected = {
    "CFBundleVersion": sys.argv[2],
    "CFBundleIdentifier": sys.argv[3],
    "CFBundleSupportedPlatforms": ["iPhoneOS"],
}
for key, value in expected.items():
    if info.get(key) != value:
        raise SystemExit(f"Unexpected {key}: {info.get(key)!r}; expected {value!r}")
PY

    STAGE_DIR="$WORK_DIR/package-$BUILD_NUMBER"
    mkdir -p "$STAGE_DIR/Payload"
    STAGED_APP="$STAGE_DIR/Payload/UPCPocket.app"
    ditto "$APP_PATH" "$STAGED_APP"
    ENTITLEMENTS="$ROOT_DIR/WidgetExtension/PocketWidgets.entitlements"
    # AltServer reads each executable's signature to request its shared App Group.
    for bundle in "$STAGED_APP/PlugIns/PocketWidgets.appex" "$STAGED_APP"; do
      codesign --force --sign - --timestamp=none --generate-entitlement-der --entitlements "$ENTITLEMENTS" "$bundle"
      codesign --verify --strict "$bundle"
      python3 - "$ENTITLEMENTS" "$bundle" <<'PY'
from pathlib import Path
import plistlib
import struct
import sys

# Read the embedded XML entitlement slot AltServer consumes. Newer versions of
# codesign can print a human-readable entitlement dictionary instead of XML.
entitlements, bundle = map(Path, sys.argv[1:])
info = plistlib.loads((bundle / "Info.plist").read_bytes())
macho = (bundle / info["CFBundleExecutable"]).read_bytes()
assert struct.unpack_from("<I", macho)[0] == 0xfeedfacf
offset = 32
embedded = None
for _ in range(struct.unpack_from("<I", macho, 16)[0]):
    command, size = struct.unpack_from("<II", macho, offset)
    if command == 0x1d:
        start, length = struct.unpack_from("<II", macho, offset + 8)
        signature = macho[start:start + length]
        magic, _, slots = struct.unpack_from(">III", signature)
        assert magic == 0xfade0cc0
        for i in range(slots):
            slot, index = struct.unpack_from(">II", signature, 12 + i * 8)
            if slot == 5:
                magic, length = struct.unpack_from(">II", signature, index)
                assert magic == 0xfade7171
                embedded = plistlib.loads(signature[index + 8:index + length])
    offset += size
requested = plistlib.loads(entitlements.read_bytes())
if requested != embedded or requested.get("com.apple.security.application-groups") != ["group.org.upcpocket.ios.widgets"]:
    raise SystemExit("Incorrect App Group in " + bundle.name + " code signature")
print("Verified App Group in " + bundle.name)

PY
    done
    IPA_NAME="UPCPocket-build-$BUILD_NUMBER-resign-arm64.ipa"
    ditto -c -k --norsrc --keepParent "$STAGE_DIR/Payload" "$IPA_DIR/$IPA_NAME"
  done

  python3 - "$IPA_DIR" "$FIRST_BUILD_NUMBER" "$SECOND_BUILD_NUMBER" "$DIAGNOSTICS_DIR/toolchain.txt" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import plistlib
import sys
import zipfile

output = Path(sys.argv[1])
builds = []
checksums = []
for number in filter(None, sys.argv[2:4]):
    filename = f"UPCPocket-build-{number}-resign-arm64.ipa"
    path = output / filename
    with zipfile.ZipFile(path) as archive:
        if any(not name.startswith("Payload/") for name in archive.namelist()):
            raise SystemExit(f"Unexpected IPA layout: {filename}")
        info = plistlib.loads(archive.read("Payload/UPCPocket.app/Info.plist"))
        if info["CFBundleVersion"] != number or info["CFBundleIdentifier"] != "org.upcpocket.ios":
            raise SystemExit(f"Incorrect version or identifier inside {filename}")
        widget_path = "Payload/UPCPocket.app/PlugIns/PocketWidgets.appex/"
        widget = plistlib.loads(archive.read(widget_path + "Info.plist"))
        # AltServer for Windows builds the extension's registration name from
        # the two bundle names. Check the actual packaged metadata before upload.
        for bundle in (info, widget):
            for key in ("CFBundleName", "CFBundleDisplayName"):
                name = bundle.get(key, bundle.get("CFBundleName", ""))
                if not isinstance(name, str) or not name.strip() or not name.isascii() or not name.isprintable():
                    raise SystemExit(f"Invalid AltServer registration name ({key}) in {bundle['CFBundleIdentifier']}")
        if (widget["CFBundleIdentifier"] != info["CFBundleIdentifier"] + ".widgets"
                or widget["CFBundleVersion"] != number
                or widget["CFBundleShortVersionString"] != info["CFBundleShortVersionString"]
                or widget["CFBundleSupportedPlatforms"] != ["iPhoneOS"]
                or widget["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.widgetkit-extension"
                or widget_path + widget["CFBundleExecutable"] not in archive.namelist()):
            raise SystemExit(f"Invalid embedded widget extension inside {filename}")
    checksum = hashlib.sha256(path.read_bytes()).hexdigest()
    checksums.append(f"{checksum}  {filename}\n")
    builds.append({
        "file": filename,
        "bundle_identifier": info["CFBundleIdentifier"],
        "version": info["CFBundleShortVersionString"],
        "build_number": number,
        "minimum_ios": info["MinimumOSVersion"],
        "architecture": "arm64",
        "platform": "iPhoneOS",
        "signing": "ad hoc with App Group entitlements, requires local re-signing before installation",
        "widget_bundle_identifier": widget["CFBundleIdentifier"],
        "sha256": checksum,
    })
manifest = {
    "source_revision": os.environ.get("GITHUB_SHA", "see diagnostics/toolchain.txt"),
    "toolchain": Path(sys.argv[4]).read_text(),
    "builds": builds,
}
(output / "build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
(output / "SHA256SUMS").write_text("".join(checksums))
print(json.dumps(builds, indent=2))
summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    with open(summary, "a") as report:
        report.write("### iPhone builds for local re-signing\n\n")
        for build in builds:
            report.write(f"- `{build['file']}` (`{build['bundle_identifier']}`) SHA-256 `{build['sha256']}`\n")
        report.write("\nSimulator results and packaging checks do not confirm installation or data retention on a real device.\n")
PY
fi
