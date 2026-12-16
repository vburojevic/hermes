#!/usr/bin/env bash
# Runs a Mac Debug build of Hermes Dev apart from the Hermes Dev you use (docs/development.md,
# Before and after screenshots §4). CFFIXED_USER_HOME moves the app's caches and Application
# Support into another folder, but cfprefsd still writes its settings (UserDefaults) to
# ~/Library/Preferences/<bundle id>.plist in your real home. So this runs a copy of the app with
# a throwaway bundle id under CFFIXED_USER_HOME, and deletes that copy, that bundle id's settings
# and the folder it made when the app ends. Your own Hermes Dev settings are never read or changed.
#
#   Scripts/run-mac-dev.sh [options] [--] [app arguments...]
#
#   --app <Hermes.app>   the build to run (build/DerivedData-mac/Build/Products/Debug/Hermes.app)
#   --home <dir>         the app's home folder, kept afterwards (default: a new folder, removed)
#   --keep-home          keep the new home folder and print where it is
#   --bundle-id <id>     the copy's bundle id, which starts with co.caffeinatedcode.hermes.dev.run.
#                        (default: that and a random suffix)
#   --keep-defaults      leave that bundle id's settings in place and print how to delete them
#   --dry-run            print what would happen and change nothing
#   --help               print this
#
# The first argument it doesn't know (a -HERMES_ flag, say) and every one after it go to the app,
# as does everything after --. It exits with the app's exit status. A run starts with no settings,
# so the app gets -HERMES_WHATS_NEW NO unless the arguments set that flag themselves.
set -euo pipefail

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }
fail() { echo "run-mac-dev: $*" >&2; exit 2; }

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/build/DerivedData-mac/Build/Products/Debug/Hermes.app"
home_dir="" keep_home=0 bundle_id="" keep_defaults=0 dry_run=0
app_args=()

while [ $# -gt 0 ]; do
  case "$1" in
    --app) [ $# -ge 2 ] || fail "--app needs a path"; app="$2"; shift 2 ;;
    --home) [ $# -ge 2 ] || fail "--home needs a folder"; home_dir="$2"; shift 2 ;;
    --keep-home) keep_home=1; shift ;;
    --bundle-id) [ $# -ge 2 ] || fail "--bundle-id needs an id"; bundle_id="$2"; shift 2 ;;
    --keep-defaults) keep_defaults=1; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; app_args=("$@"); break ;;
    *) app_args=("$@"); break ;;
  esac
done

# With no settings What's New takes each run for an update, and its sheet keeps -HERMES_QUIT_AFTER
# from quitting the app, so a run skips it unless asked for it.
case " ${app_args[*]-} " in
  *" -HERMES_WHATS_NEW "*) ;;
  *) app_args+=(-HERMES_WHATS_NEW NO) ;;
esac

throwaway_prefix="co.caffeinatedcode.hermes.dev.run."
[ -n "$bundle_id" ] || bundle_id="$throwaway_prefix$$-$RANDOM$RANDOM"
# The id names settings and files this script deletes, so it may hold only what a bundle id can,
# and it must be a throwaway one: never a real Hermes's, an extension's or another app's.
[[ "$bundle_id" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail "not a bundle id: $bundle_id"
case "$bundle_id" in
  "$throwaway_prefix"?*) ;;
  *) fail "refusing $bundle_id: its settings are deleted afterwards, so it must start with" \
       "$throwaway_prefix" ;;
esac
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

app="${app%/}"
[ -f "$app/Contents/Info.plist" ] \
  || fail "no app at $app (build the Mac Debug build first, or pass --app)"
source_id="$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" \
  || fail "can't read the bundle id of $app"
[ "$(lower "$bundle_id")" != "$(lower "$source_id")" ] \
  || fail "refusing $bundle_id: it is the bundle id of the app it copies"
executable="$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist")" \
  || fail "can't read the executable name of $app"
if [ -n "$home_dir" ]; then
  [ "$(cd "$home_dir" 2>/dev/null && pwd -P)" != "$(cd "$HOME" && pwd -P)" ] \
    || fail "--home is your own home folder"
fi

if [ "$dry_run" = 1 ]; then
  echo "Would copy $app"
  echo "  and give the copy the bundle id $bundle_id (it is $source_id), signed ad hoc" \
    "without Hardened Runtime"
  echo "Would run Contents/MacOS/$executable with CFFIXED_USER_HOME=${home_dir:-<a new folder>}"
  [ ${#app_args[@]} -eq 0 ] || printf '  and the arguments:%s\n' "$(printf ' %q' "${app_args[@]}")"
  if [ "$keep_defaults" = 1 ]; then
    echo "Would leave the settings of $bundle_id in place"
  else
    echo "Would then delete the settings of $bundle_id and the copy"
  fi
  exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/hermes-dev-run.XXXXXX")"
made_home=0
child=""

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
    kill -TERM "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
  fi
  if [ "$keep_defaults" = 1 ]; then
    echo "run-mac-dev: kept the settings of $bundle_id;" \
      "delete them with: defaults delete $bundle_id" >&2
  else
    env -u CFFIXED_USER_HOME defaults delete "$bundle_id" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/Preferences/$bundle_id.plist" \
      "$HOME/Library/Preferences/ByHost/$bundle_id".????????-????-????-????-????????????.plist
    rm -rf "$HOME/Library/Saved Application State/$bundle_id.savedState"
  fi
  rm -rf "$work"
  if [ "$made_home" = 1 ]; then
    if [ "$keep_home" = 1 ]; then
      echo "run-mac-dev: kept the app's home folder: $home_dir" >&2
    else
      rm -rf "$home_dir"
    fi
  fi
  exit "$status"
}
trap cleanup EXIT

# A signal goes on to the app as SIGTERM (an app started in the background ignores SIGINT); the
# script ends when the app does and cleans up after it.
on_signal() {
  if [ -n "$child" ]; then kill -TERM "$child" 2>/dev/null || true; else exit $((128 + $1)); fi
}
trap 'on_signal 2' INT
trap 'on_signal 15' TERM

if [ -z "$home_dir" ]; then
  home_dir="$(mktemp -d "${TMPDIR:-/tmp}/hermes-dev-home.XXXXXX")"
  made_home=1
else
  mkdir -p "$home_dir"
fi

# A clone costs nothing on APFS; elsewhere it is a plain copy.
copy="$work/$(basename "$app")"
cp -cR "$app" "$copy" 2>/dev/null || { rm -rf "$copy"; cp -R "$app" "$copy"; }
plutil -replace CFBundleIdentifier -string "$bundle_id" "$copy/Contents/Info.plist"

# The new Info.plist breaks the app's seal, so sign it again ad hoc with the entitlements it had.
# Nested code (frameworks, extensions) is signed first, so a build a team signed still loads it.
# The signing flags stay behind: a build with Hardened Runtime has library validation, which
# refuses ad hoc code (it has no team id), so the copy would stop in dyld before main on
# Hermes.debug.dylib or Sparkle.framework.
# Keeping "flags" alone keeps the runtime flag too, so neither is carried over.
entitlements="$work/entitlements.plist"
codesign -d --entitlements - --xml "$app" >"$entitlements" 2>/dev/null || : >"$entitlements"
# codesign says "replacing existing signature" every time, so its words show only when it fails.
sign() {
  local out
  out="$(codesign --force --sign - "$@" 2>&1)" || { echo "$out" >&2; fail "couldn't sign the copy"; }
}
while IFS= read -r path; do
  sign --preserve-metadata=identifier,entitlements "$path"
done < <(find "$copy/Contents" -mindepth 2 \( -name '*.framework' -o -name '*.dylib' \
  -o -name '*.appex' -o -name '*.xpc' -o -name '*.app' \) -prune -print 2>/dev/null | sort)
if [ -s "$entitlements" ]; then
  sign --entitlements "$entitlements" "$copy"
else
  sign "$copy"
fi

CFFIXED_USER_HOME="$home_dir" "$copy/Contents/MacOS/$executable" ${app_args[@]+"${app_args[@]}"} &
child=$!
echo "run-mac-dev: $executable (pid $child) runs as $bundle_id with its home in $home_dir" >&2

status=0
while :; do
  status=0
  wait "$child" || status=$?
  kill -0 "$child" 2>/dev/null || break
done
child=""
exit "$status"
