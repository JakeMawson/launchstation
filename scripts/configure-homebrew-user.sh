#!/bin/zsh
set -euo pipefail

umask 077

LABEL="com.jakemawson.launchstation.service"
EXPECTED_BUNDLE_ID="com.jakemawson.launchstation"
MODE="install"
APP_PATH=""

fail() {
  print -u2 -- "Launch Station setup refused: $*"
  exit 2
}

usage() {
  print -u2 -- "usage: configure-homebrew-user.sh [--install APP_PATH | --uninstall]"
}

while (( $# > 0 )); do
  case "$1" in
    --install)
      (( $# >= 2 )) || fail "--install requires an absolute app path"
      MODE="install"
      APP_PATH="$2"
      shift 2
      ;;
    --uninstall)
      MODE="uninstall"
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      usage
      fail "unknown argument: $1"
      ;;
  esac
done

CURRENT_UID=$(/usr/bin/id -u)
[[ "$CURRENT_UID" != "0" && -z "${SUDO_USER:-}" && -z "${SUDO_UID:-}" && -z "${SUDO_COMMAND:-}" ]] || \
  fail "run as the logged-in user without sudo"

# Structured Homebrew install steps run with a sandbox-owned HOME. zsh expands
# the authenticated account's tilde from the local account database without the
# external directory-service lookup that Homebrew's sandbox terminates. The
# ownership and real-directory checks below still reject an unsafe resolution.
CURRENT_USER="${USER:-}"
[[ -n "$CURRENT_USER" && "$CURRENT_USER" != *$'\n'* && "$CURRENT_USER" != *$'\r'* ]] || \
  fail "could not resolve the current user name"
RESOLVED_HOME="$(print -r -- ~${CURRENT_USER})"
[[ -n "$RESOLVED_HOME" && "$RESOLVED_HOME" == /* && "$RESOLVED_HOME" != *$'\n'* && "$RESOLVED_HOME" != *$'\r'* ]] || \
  fail "could not resolve the current user's home directory"
HOME="$RESOLVED_HOME"
export HOME

DOMAIN="gui/$CURRENT_UID"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
STATE_DIRECTORY="$HOME/Library/Application Support/Launch Station"
LOG_DIRECTORY="$HOME/Library/Logs/Launch Station"
SERVICE_METADATA="$STATE_DIRECTORY/service.json"

require_real_directory() {
  [[ -d "$1" && ! -L "$1" ]] || fail "$2 must be a real directory: $1"
}

require_regular_file() {
  [[ -f "$1" && ! -L "$1" ]] || fail "$2 must be a regular file: $1"
}

require_user_owned() {
  [[ "$(/usr/bin/stat -f '%u' "$1")" == "$CURRENT_UID" ]] || fail "$2 is not owned by the current user: $1"
}

job_is_loaded() {
  /bin/launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1
}

launchd_pid() {
  /bin/launchctl print "$DOMAIN/$LABEL" 2>/dev/null \
    | /usr/bin/awk '$1 == "pid" && $2 == "=" { print $3; exit }'
}

metadata_value() {
  /usr/bin/plutil -extract "$1" raw -o - "$SERVICE_METADATA" 2>/dev/null || true
}

existing_agent_value() {
  /usr/bin/plutil -extract "$1" raw -expect "$2" -o - "$agent_snapshot" 2>/dev/null || true
}

case "${LAUNCH_STATION_SETUP_MODE:-}" in
  "") ;;
  verify-only) MODE="verify" ;;
  stage-only) MODE="stage" ;;
  *) fail "unsupported setup mode" ;;
esac

if [[ "$MODE" == "uninstall" ]]; then
  if job_is_loaded; then
    /bin/launchctl bootout "$DOMAIN/$LABEL"
  fi
  if [[ -e "$LAUNCH_AGENT" || -L "$LAUNCH_AGENT" ]]; then
    require_regular_file "$LAUNCH_AGENT" "installed LaunchAgent"
    require_user_owned "$LAUNCH_AGENT" "installed LaunchAgent"
    [[ "$(/usr/bin/plutil -extract Label raw -expect string -o - "$LAUNCH_AGENT" 2>/dev/null)" == "$LABEL" ]] || \
      fail "installed LaunchAgent has an unexpected label"
    /bin/rm -f -- "$LAUNCH_AGENT"
  fi
  print -- "Removed the Launch Station service contract. Launcher data was preserved."
  exit 0
fi

[[ -n "$APP_PATH" && "$APP_PATH" == /* && "$APP_PATH" != *$'\n'* && "$APP_PATH" != *$'\r'* && "$APP_PATH" != *'"'* && "$APP_PATH" != *'\\'* ]] || \
  fail "--install requires a one-line absolute app path"
APP_PATH="${APP_PATH:a}"
require_real_directory "$APP_PATH" "application bundle"
require_regular_file "$APP_PATH/Contents/Info.plist" "application Info.plist"
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -expect string -o - "$APP_PATH/Contents/Info.plist" 2>/dev/null)" == "$EXPECTED_BUNDLE_ID" ]] || \
  fail "application bundle identifier is not $EXPECTED_BUNDLE_ID"
expected_version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -expect string -o - "$APP_PATH/Contents/Info.plist" 2>/dev/null) || \
  fail "application bundle version is missing or invalid"
[[ -n "$expected_version" && "$expected_version" != *$'\n'* && "$expected_version" != *$'\r'* ]] || \
  fail "application bundle version is missing or invalid"
[[ -x "$APP_PATH/Contents/Helpers/launchstationd" && ! -L "$APP_PATH/Contents/Helpers/launchstationd" ]] || \
  fail "application daemon is missing or unsafe"
/usr/bin/codesign --verify --deep --strict "$APP_PATH" >/dev/null 2>&1 || \
  fail "application code signature is invalid"

TEMPLATE="$APP_PATH/Contents/Resources/LaunchStationLaunchAgent.plist"
require_regular_file "$TEMPLATE" "bundled LaunchAgent template"

if [[ "$MODE" == "verify" ]]; then
  print -- "Verified Launch Station Homebrew application payload."
  exit 0
fi

require_real_directory "$HOME" "home directory"
require_user_owned "$HOME" "home directory"
require_real_directory "$HOME/Library" "Library directory"
require_real_directory "$HOME/Library/Application Support" "Application Support directory"
require_real_directory "$HOME/Library/Logs" "Logs directory"
launch_agents_directory="${LAUNCH_AGENT:h}"
if [[ ! -e "$launch_agents_directory" && ! -L "$launch_agents_directory" ]]; then
  /bin/mkdir -p -m 0700 "$launch_agents_directory"
fi
require_real_directory "$launch_agents_directory" "LaunchAgents directory"
require_user_owned "$launch_agents_directory" "LaunchAgents directory"

for directory in "$STATE_DIRECTORY" "$LOG_DIRECTORY"; do
  if [[ -e "$directory" || -L "$directory" ]]; then
    require_real_directory "$directory" "managed directory"
    require_user_owned "$directory" "managed directory"
  else
    /bin/mkdir -m 0700 "$directory"
  fi
done

temporary_agent="$HOME/Library/LaunchAgents/.$LABEL.$$.tmp"
[[ ! -e "$temporary_agent" && ! -L "$temporary_agent" ]] || fail "temporary LaunchAgent path already exists"
agent_snapshot=""
cleanup() {
  /bin/rm -f -- "$temporary_agent"
  if [[ -n "$agent_snapshot" ]]; then
    /bin/rm -f -- "$agent_snapshot"
  fi
}
trap cleanup EXIT INT TERM

# BEGIN RENDERED_SERVICE_CONTRACT
/bin/cp "$TEMPLATE" "$temporary_agent"
daemon_path="$APP_PATH/Contents/Helpers/launchstationd"
/usr/bin/plutil -replace ProgramArguments -json "[\"$daemon_path\"]" "$temporary_agent"
/usr/bin/plutil -replace EnvironmentVariables.PATH -string "$HOME/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin" "$temporary_agent"
/usr/bin/plutil -replace StandardOutPath -string "$LOG_DIRECTORY/service.log" "$temporary_agent"
/usr/bin/plutil -replace StandardErrorPath -string "$LOG_DIRECTORY/service-error.log" "$temporary_agent"
/usr/bin/plutil -replace KeepAlive -bool true "$temporary_agent"
/bin/chmod 0600 "$temporary_agent"
/usr/bin/plutil -lint "$temporary_agent" >/dev/null

# Syntax alone accepts a top-level array (the observed broken installation).
# Validate the complete rendered job before publishing anything launchd will use.
[[ "$(/usr/bin/plutil -extract Label raw -expect string -o - "$temporary_agent")" == "$LABEL" ]] || fail "rendered service label is invalid"
[[ "$(/usr/bin/plutil -extract ProgramArguments raw -expect array -o - "$temporary_agent")" == 1 \
  && "$(/usr/bin/plutil -extract ProgramArguments.0 raw -expect string -o - "$temporary_agent")" == "$daemon_path" ]] || fail "rendered daemon arguments are invalid"
[[ "$(/usr/bin/plutil -extract RunAtLoad raw -expect bool -o - "$temporary_agent")" == true ]] || fail "rendered service must start at login"
[[ "$(/usr/bin/plutil -extract KeepAlive raw -expect bool -o - "$temporary_agent")" == true ]] || fail "rendered service must restart after exit"
[[ "$(/usr/bin/plutil -extract StandardOutPath raw -expect string -o - "$temporary_agent")" == "$LOG_DIRECTORY/service.log" ]] || fail "rendered log path is invalid"
[[ "$(/usr/bin/plutil -extract StandardErrorPath raw -expect string -o - "$temporary_agent")" == "$LOG_DIRECTORY/service-error.log" ]] || fail "rendered error log path is invalid"
# END RENDERED_SERVICE_CONTRACT

if [[ -e "$LAUNCH_AGENT" || -L "$LAUNCH_AGENT" ]]; then
  require_regular_file "$LAUNCH_AGENT" "installed LaunchAgent"
  require_user_owned "$LAUNCH_AGENT" "installed LaunchAgent"
  if /usr/bin/cmp -s "$temporary_agent" "$LAUNCH_AGENT"; then
    /bin/rm -f -- "$temporary_agent"
  else
    if [[ "$MODE" == "stage" ]]; then
      # Upgrade can leave behind a malformed job or one that points to an app
      # that has moved. Stage the trusted definition without invoking launchctl
      # from Homebrew's sandbox, and retain the exact previous registration.
      agent_snapshot=$(/usr/bin/mktemp "$launch_agents_directory/.$LABEL.backup.XXXXXXXX")
      /bin/cp "$LAUNCH_AGENT" "$agent_snapshot"
      installed_label="$(existing_agent_value Label string)"
      [[ -z "$installed_label" || "$installed_label" == "$LABEL" ]] || \
        fail "installed LaunchAgent has an unexpected label"
      [[ "$(existing_agent_value Disabled bool)" != true ]] || \
        fail "the existing Launch Station service definition is explicitly disabled"
      for program_key in Program ProgramArguments.0; do
        installed_program="$(existing_agent_value "$program_key" string)"
        if [[ -n "$installed_program" && "$installed_program" != "$daemon_path" && ( -e "$installed_program" || -L "$installed_program" ) ]]; then
          fail "the existing Launch Station service points to another installed executable"
        fi
      done
      require_regular_file "$LAUNCH_AGENT" "installed LaunchAgent"
      require_user_owned "$LAUNCH_AGENT" "installed LaunchAgent"
      /usr/bin/cmp -s "$agent_snapshot" "$LAUNCH_AGENT" || \
        fail "the installed LaunchAgent changed during staging; retry the install"
      preserved_agent="$agent_snapshot"
      agent_snapshot=""
      /bin/mv -f "$temporary_agent" "$LAUNCH_AGENT"
      print -- "Preserved the previous Launch Station service definition at $preserved_agent."
    else
      job_is_loaded && fail "a loaded Launch Station service uses a different app path; leave it running and reconcile it explicitly"
      /bin/mv -f "$temporary_agent" "$LAUNCH_AGENT"
    fi
  fi
else
  /bin/mv "$temporary_agent" "$LAUNCH_AGENT"
fi

trap - EXIT INT TERM
if [[ "$MODE" == "stage" ]]; then
  print -- "Staged the Launch Station service contract. It will start on the next normal Launch Station app or CLI connection. Existing launcher data was not modified."
  exit 0
fi

previous_pid=""
service_restarted=false
restart_pid_must_change=false
if job_is_loaded; then
  previous_pid="$(launchd_pid)"
  if [[ "$previous_pid" == <-> ]]; then
    restart_pid_must_change=true
  fi

  # Homebrew has already replaced the app bundle before postflight runs. Force launchd to
  # restart this exact registered job so the resident daemon cannot remain on the previous
  # release. Stable managed child processes are recovered by the replacement daemon.
  /bin/launchctl kickstart -k "$DOMAIN/$LABEL"
  service_restarted=true
else
  /bin/launchctl bootstrap "$DOMAIN" "$LAUNCH_AGENT"
  /bin/launchctl kickstart "$DOMAIN/$LABEL"
fi

# Homebrew should not return a successful install while the authenticated local
# API is still racing launchd startup or while launchd still reports the former
# daemon. This is a read-only catalog request; it neither creates nor rewrites
# launcher records, and the client has its own bounded readiness/recovery policy.
LAUNCH_CLI="$APP_PATH/Contents/Resources/bin/launch"
[[ -x "$LAUNCH_CLI" && ! -L "$LAUNCH_CLI" ]] || fail "application CLI is missing or unsafe"
service_ready=false
for attempt in {1..30}; do
  current_pid="$(launchd_pid)"
  metadata_pid="$(metadata_value pid)"
  metadata_version="$(metadata_value version)"
  if [[ "$current_pid" == <-> \
        && "$metadata_pid" == "$current_pid" \
        && "$metadata_version" == "$expected_version" \
        && ( "$service_restarted" != true \
          || "$restart_pid_must_change" != true \
          || "$current_pid" != "$previous_pid" ) ]] \
      && "$LAUNCH_CLI" list --json >/dev/null 2>&1; then
    service_ready=true
    break
  fi
  (( attempt < 30 )) && /bin/sleep 1
done
[[ "$service_ready" == "true" ]] || \
  fail "the exact Launch Station $expected_version service did not become ready after installation"

print -- "Configured Launch Station for the current user. Existing launcher data was not modified."
