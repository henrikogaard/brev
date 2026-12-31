#!/usr/bin/env bash
# Temporary: takes Brev's own pictures. take.sh <out>
set -euo pipefail
out="$1"; here="$(cd "$(dirname "$0")" && pwd)"; mkdir -p "$out"
target="$(TZ=Europe/Oslo date -j -f '%Y-%m-%d %H:%M:%S' '2027-01-14 09:41:05' +%s)"
xcrun simctl list devicetypes | grep -E 'iPhone 17 Pro |iPhone 17 Pro$|Duo|11-inch \(M5\)' || true
create() { # <name>
  read -r runtime type < <(xcrun simctl list runtimes --json | jq -r --arg model "$1" '
    [.runtimes[] | select(.platform == "iOS" and .version == "27.2" and .isAvailable) | .identifier as $r
      | .supportedDeviceTypes[] | select(.name == $model) | "\($r) \(.identifier)"] | first // empty') || return 1
  [[ -n "${type:-}" ]] || return 1
  xcrun simctl create "Gallery $1" "$type" "$runtime"
}
phone="$(create 'iPhone 17 Pro')"
pad="$(create 'iPad Pro 11-inch (M5)' || true)"
duo="$(create 'iPhone Duo' || true)"
echo "phone=$phone pad=$pad duo=$duo"
xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=17.0 -dynamiclib -framework CoreFoundation -o "$out/clock.dylib" "$here/clock.c"
codesign -s - "$out/clock.dylib"
printf '#import <Foundation/Foundation.h>\nint main(void) { printf("%%s\\n", [[[NSDate date] description] UTF8String]); return 0; }\n' > "$out/now.m"
xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=17.0 -framework Foundation -o "$out/now" "$out/now.m"

(for d in $phone $pad $duo; do xcrun simctl boot "$d"; done) &
options=(-workspace Brev.xcworkspace -scheme BrevIOSUITests -skipMacroValidation)
xcodebuild build-for-testing "${options[@]}" -destination "platform=iOS Simulator,id=$phone" | grep -E 'error|warning: unre|BUILD|TEST BUILD' || true
wait
xcrun simctl bootstatus "$phone" -b >/dev/null
echo "Clock check: $(SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$out/clock.dylib" SIMCTL_CHILD_CLOCK_SHIFT=$((target - $(date +%s))) xcrun simctl spawn "$phone" "$out/now" || true)"

shots() { # <udid> <name> <tests...>
  local id="$1" name="$2"; shift 2
  [[ -n "$id" ]] || { echo "No $name simulator"; return 0; }
  xcrun simctl bootstatus "$id" -b >/dev/null
  xcrun simctl status_bar "$id" override --time '2027-01-14T09:41:00+01:00' --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 \
    || xcrun simctl status_bar "$id" override --time '9:41' --wifiBars 3 --cellularBars 4 --batteryState charged --batteryLevel 100 || true
  local only=(); for t in "$@"; do only+=(-only-testing "BrevIOSUITests/GalleryUITests/$t"); done
  TEST_RUNNER_GALLERY_CLOCK="$out/clock.dylib" TEST_RUNNER_GALLERY_TIME="$target" \
    xcodebuild test-without-building "${options[@]}" -destination "platform=iOS Simulator,id=$id" \
    -resultBundlePath "$out/$name.xcresult" -parallel-testing-enabled NO "${only[@]}" | grep -E "Test Case|error|Executed|TEST" || true
  xcrun xcresulttool export attachments --path "$out/$name.xcresult" --output-path "$out/pictures/$name" || true
}
shots "$phone" phone testPhoneLight testPhoneDark
xcrun simctl shutdown "$phone" || true
shots "$pad" pad testPadLight testPadDark
xcrun simctl shutdown "$pad" || true
shots "$duo" duo testDuoLight testDuoDark
ls -R "$out/pictures" | head -80
