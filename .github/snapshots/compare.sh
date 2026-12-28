#!/usr/bin/env bash
# Compare the snapshot suites in a list with their committed references.
# Never changes one: a missing reference fails like a mismatch.
#
# Usage: compare.sh <suite list> <xcodebuild destination> <output directory>
#
# The output directory gets <package>/<suite>/<snapshot>.{expected,actual,diff}.png
# for every mismatch, and only .actual.png for a test without a reference. The
# result of every package goes to the job summary.

set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
list="$1"
destination="$2"
output="$3"
summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
work="$(mktemp -d)"
result=0

mkdir -p "$output"
# A test without a reference fails and leaves its picture among the others.
export TEST_RUNNER_SNAPSHOT_TESTING_RECORD=missing

for package in $(awk 'NF && $1 !~ /^#/ { print $1 }' "$list" | sort -u); do
  suites=()
  while read -r suite; do
    suites+=("$suite")
  done < <(awk -v package="$package" '$1 == package { print $2 }' "$list")

  bundle="$work/$package.xcresult"
  actual="$work/$package"
  references="$root/packages/$package/Tests/${package}Tests/__Snapshots__"
  mkdir -p "$actual"
  (
    cd "$root/packages/$package" &&
      TEST_RUNNER_SNAPSHOT_ARTIFACTS="$actual" xcodebuild test \
        -scheme "$package" \
        -destination "$destination" \
        -derivedDataPath "$work/DerivedData" \
        -resultBundlePath "$bundle" \
        -skipMacroValidation \
        -parallel-testing-enabled NO \
        -testLanguage en \
        -testRegion en_US \
        "${suites[@]/#/-only-testing:${package}Tests/}"
  ) || result=1

  swift "$here/collect-images.swift" "$actual" "$references" "$output/$package" || result=1
  while IFS= read -r -d '' picture; do
    mkdir -p "$output/$package/${picture%/*}"
    cp "$references/$picture" "$output/$package/${picture%.png}.actual.png"
    echo "No reference: $package/$picture"
  done < <(git -C "$references" ls-files --others -z -- '*.png')

  # xcodebuild ignores a selector that matches nothing, so check that every
  # listed suite really ran.
  ran="$(xcrun xcresulttool get test-results tests --path "$bundle" |
    jq -r '.. | objects | select(.nodeType == "Test Case") | .nodeIdentifier')"
  {
    echo "### $package"
    xcrun xcresulttool get test-results summary --path "$bundle" |
      jq -r '"\(.passedTests) tests passed, \(.failedTests) failed, \(.skippedTests) were skipped.",
        "", (.testFailures[] | "- `\(.testIdentifierString)`: \(.failureText | split("\n")[0])")'
    echo
  } >> "$summary"
  if [[ -z "$ran" ]]; then
    echo "::error::$package ran no snapshot tests"
    result=1
    continue
  fi
  for suite in "${suites[@]}"; do
    if ! grep -q "^$suite" <<< "$ran"; then
      echo "::error::$package/$suite is listed in ${list##*/} but ran no tests"
      result=1
    fi
  done
done

exit "$result"
