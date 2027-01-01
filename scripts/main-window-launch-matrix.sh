#!/usr/bin/env bash
# Launches an isolated mock test build across languages, AI Sidebar states and
# window sizes, and fails if any launch quits. Guards against AppKit layout
# loops in the main window that only appear at some sizes in some languages
# (#407: the empty reader asked for more height than an English window had).
#
# Usage:
#   ./script/build_and_run.sh --build-only --isolated-mock
#   scripts/main-window-launch-matrix.sh "<path to Brev Test (date).app>"
#
# Each language and AI Sidebar state gets one launch at the default window
# size (no saved frame), then one launch per height at the matrix width.
#
# Options (environment):
#   BREV_MATRIX_LANGUAGES   space-separated AppleLanguages values (default: "en nb")
#   BREV_MATRIX_AI_SIDEBAR  space-separated AI Sidebar states, "closed" and/or "open" (default: both)
#   BREV_MATRIX_HEIGHTS     space-separated window heights in points (default: 700 to 900, step 10)
#   BREV_MATRIX_WIDTH       window width in points (default: 1440)
#   BREV_MATRIX_SETTLE      seconds to wait before checking the app is alive (default: 6)
#
# Needs a logged-in macOS GUI session. Run it on the Mac mini, not on a Mac
# someone is working on: every launch opens a window.

set -euo pipefail

app="${1:-}"
if [[ -z "$app" || ! -d "$app" ]]; then
  echo "usage: $0 <isolated mock test app bundle>" >&2
  exit 2
fi
# `ps` lists the running app by its absolute path; a relative path would never
# match, so every launch would read as a quit and stay open.
app="$(cd "$app" && pwd -P)"

plist="$app/Contents/Info.plist"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
case "$bundle_id" in
  *.test.mock.*) ;;
  *)
    echo "error: $bundle_id is not an isolated mock test build; refusing to change its window state" >&2
    exit 2
    ;;
esac

languages="${BREV_MATRIX_LANGUAGES:-en nb}"
sidebar_states="${BREV_MATRIX_AI_SIDEBAR:-closed open}"
heights="${BREV_MATRIX_HEIGHTS:-$(seq -s ' ' 700 10 900)}"
width="${BREV_MATRIX_WIDTH:-1440}"
settle="${BREV_MATRIX_SETTLE:-6}"
prefs="$HOME/Library/Containers/$bundle_id/Data/Library/Preferences/$bundle_id"
# AppKit's autosaved frame sizes the window before its first layout; Brev's own
# store (`brevRestoresWindowFrame`) re-applies its key just after launch. Both
# are set, the way a relaunch after a resize finds them.
appkit_frame_key="NSWindow Frame brev-main-AppWindow-1"
brev_frame_key="brev.window.frame.BrevMainWindow"
app_binary="$app/Contents/MacOS/$executable"

for state in $sidebar_states; do
  case "$state" in
    closed | open) ;;
    *)
      echo "error: unknown AI Sidebar state '$state' (use closed or open)" >&2
      exit 2
      ;;
  esac
done

running_pid() {
  # Exact executable-path match; the bundle name contains regex metacharacters.
  ps -axo pid=,comm= | awk -v target="$app_binary" '
    { pid = $1; $1 = ""; sub(/^ +/, ""); if ($0 == target) { print pid; exit } }
  '
}

if [[ -n "$(running_pid)" ]]; then
  echo "error: $executable from this bundle is already running; quit it first" >&2
  exit 2
fi

source "$(dirname "${BASH_SOURCE[0]}")/require-native-host.sh"

# Launches once and reports whether the app is still running after the settle
# time. Quits the app before returning.
launch_survives() {
  local language="$1" presented="$2" pid
  open -n --env BREV_USE_MOCK=1 "$app" --args \
    -AppleLanguages "($language)" -mail.aiSidebar.presented "$presented"
  sleep "$settle"
  pid="$(running_pid)"
  [[ -n "$pid" ]] || return 1
  kill "$pid"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  return 0
}

failures=()
for language in $languages; do
  for state in $sidebar_states; do
    presented=NO
    [[ "$state" == open ]] && presented=YES
    results=""
    defaults delete "$prefs" "$appkit_frame_key" >/dev/null 2>&1 || true
    defaults delete "$prefs" "$brev_frame_key" >/dev/null 2>&1 || true
    if launch_survives "$language" "$presented"; then
      results+=" default:ok"
    else
      results+=" default:QUIT"
      failures+=("$language/$state@default")
    fi
    for height in $heights; do
      defaults write "$prefs" "$appkit_frame_key" -string "120 60 $width $height 0 0 1920 1050 "
      defaults write "$prefs" "$brev_frame_key" -string "{{120, 60}, {$width, $height}}"
      if launch_survives "$language" "$presented"; then
        results+=" $height:ok"
      else
        results+=" $height:QUIT"
        failures+=("$language/$state@${width}x$height")
      fi
    done
    echo "$language, AI Sidebar $state:$results"
  done
done

if ((${#failures[@]} > 0)); then
  echo "main-window-launch-matrix: the app quit at launch for: ${failures[*]}" >&2
  echo "Check ~/Library/Logs/DiagnosticReports for the matching crash reports." >&2
  exit 1
fi
echo "main-window-launch-matrix: OK"
