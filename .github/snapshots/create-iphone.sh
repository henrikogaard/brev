#!/usr/bin/env bash
# Create the iPhone 17 Pro that most iOS references were recorded on and print
# its xcodebuild destination. The hosted images ship other iPhone models.
# Usage: create-iphone.sh <iOS version>

set -euo pipefail

model="iPhone 17 Pro"
read -r runtime type < <(
  xcrun simctl list runtimes --json |
    jq -r --arg version "$1" --arg model "$model" '
      [.runtimes[] | select(.platform == "iOS" and .version == $version and .isAvailable)
        | .identifier as $runtime
        | .supportedDeviceTypes[] | select(.name == $model) | "\($runtime) \(.identifier)"]
      | first // empty'
) || { echo "create-iphone: no iOS $1 runtime supports $model" >&2; exit 1; }

echo "platform=iOS Simulator,id=$(xcrun simctl create "$model" "$type" "$runtime")"
