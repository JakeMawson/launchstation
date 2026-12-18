#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
fixture=$(/usr/bin/mktemp -d -t launchstation-render-contract)
# Retain the small generated fixture for evidence; no user service is touched.
TEMPLATE="$ROOT/Resources/com.jakemawson.launchstation.service.plist"
temporary_agent="$fixture/rendered.plist"
APP_PATH="$fixture/Applications/Launch Station.app"
HOME="$fixture/User & Spaces"
LOG_DIRECTORY="$HOME/Library/Logs/Launch Station"
LABEL="com.jakemawson.launchstation.service"
fail() { print -u2 -- "$*"; exit 1; }

# Execute the exact production rendering block with fixture-only paths. This catches
# valid-but-wrong plist roots, escaped JSON comparisons, and array index insertion.
render_block=$(/usr/bin/sed -n '/^# BEGIN RENDERED_SERVICE_CONTRACT$/,/^# END RENDERED_SERVICE_CONTRACT$/p' "$ROOT/scripts/configure-homebrew-user.sh")
[[ -n "$render_block" ]] || fail "Missing production render block"
eval "$render_block"
[[ "$(/usr/bin/plutil -extract Label raw -o - "$temporary_agent")" == "$LABEL" ]] || fail "Lost dictionary root"
[[ "$(/usr/bin/plutil -extract ProgramArguments raw -expect array -o - "$temporary_agent")" == 1 ]] || fail "Duplicated daemon argument"
[[ "$(/usr/bin/plutil -extract KeepAlive raw -expect bool -o - "$temporary_agent")" == true ]] || fail "Missing automatic restart"
# Rendering repeatedly must keep one argument and the complete dictionary.
eval "$render_block"
[[ "$(/usr/bin/plutil -extract ProgramArguments raw -expect array -o - "$temporary_agent")" == 1 ]] || fail "Repeated rendering duplicated arguments"
print -- "LaunchAgent rendering contracts PASS: $temporary_agent"

# A signed app provides the exact payload checked by the bundled setup helper.
# Pass its path to exercise first-install staging without touching the user's job.
if (( $# == 0 )); then
  exit 0
fi
(( $# == 1 )) || fail "usage: launch-agent-rendering.sh [signed-app-path]"
candidate="${1:A}"
helper="$candidate/Contents/Resources/bin/configure-launch-station"
fresh_home="$fixture/Fresh Home"
/bin/mkdir -p "$fresh_home/Library/Application Support" "$fresh_home/Library/Logs"
agent="$fresh_home/Library/LaunchAgents/$LABEL.plist"

run_staging() {
  /bin/zsh -fc '
    hash -d launchstation_fixture="$1"
    export USER=launchstation_fixture LAUNCH_STATION_SETUP_MODE=stage-only
    [[ "$(print -r -- ~${USER})" == "$1" ]] || exit 98
    source "$2" --install "$3"
  ' _ "$1" "$helper" "$candidate"
}

run_staging "$fresh_home"
[[ "$(/usr/bin/plutil -extract Label raw -expect string -o - "$agent")" == "$LABEL" ]] || fail "First install did not stage the LaunchAgent"
[[ "$(/usr/bin/plutil -extract ProgramArguments.0 raw -expect string -o - "$agent")" == "$candidate/Contents/Helpers/launchstationd" ]] || fail "First install staged the wrong daemon"
/bin/cp "$agent" "$fixture/first-install.plist"
run_staging "$fresh_home"
/usr/bin/cmp "$fixture/first-install.plist" "$agent" || fail "Repeated staging changed the LaunchAgent"

linked_home="$fixture/Symlink Home"
/bin/mkdir -p "$linked_home/Library/Application Support" "$linked_home/Library/Logs" "$fixture/Unexpected Destination"
/bin/ln -s "$fixture/Unexpected Destination" "$linked_home/Library/LaunchAgents"
if run_staging "$linked_home" >"$fixture/symlink-rejected.log" 2>&1; then
  fail "Staging accepted a symlinked LaunchAgents directory"
fi
/usr/bin/grep -q 'LaunchAgents directory must be a real directory' "$fixture/symlink-rejected.log" || fail "Staging rejected the symlink fixture for an unexpected reason"
[[ ! -e "$fixture/Unexpected Destination/$LABEL.plist" ]] || fail "Staging wrote to the symlink destination"
print -- "LaunchAgent first-install staging PASS: $agent"
