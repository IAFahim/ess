#!/bin/sh
set -eu

ess=${1:?usage: scripts/smoke-macos.sh /path/to/ess}
ess="$(cd "$(dirname "$ess")" && pwd)/$(basename "$ess")"
scripts="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d /tmp/ess-macos.XXXXXXXX)"
watch_pid=
watch_log="$work/watch.log"

stop_watch() {
  [ -n "$watch_pid" ] || return 0
  kill "$watch_pid" 2>/dev/null || :
  wait "$watch_pid" 2>/dev/null || :
  watch_pid=
}
cleanup() {
  stop_watch
  rm -rf "$work"
}
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  [ ! -f "$watch_log" ] || cat "$watch_log" >&2
  exit 1
}
wait_for() {
  label=$1
  shift
  checks=0
  until "$@"; do
    [ "$checks" -lt 60 ] && kill -0 "$watch_pid" 2>/dev/null || fail "$label"
    checks=$((checks + 1))
    sleep 1
  done
}

trap cleanup EXIT
trap 'exit 1' HUP INT TERM
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE
export HOME="$work/home" ESS_HOME="$work/state" TMPDIR="$work/tmp"
export XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" GH_CONFIG_DIR="$work/gh"
export GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=file
export LC_ALL=C GH_CALLS="$work/gh.log" PATH="$work/bin:$PATH"
mkdir -p "$HOME" "$TMPDIR" "$work/bin" "$work/door"
git config --file "$GIT_CONFIG_GLOBAL" user.name 'ESS smoke'
git config --file "$GIT_CONFIG_GLOBAL" user.email smoke@example.invalid
cat > "$work/bin/gh" <<'GH'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_CALLS"
case "$*" in
  --version) printf '%s\n' 'gh version 0.0.0 (offline fixture)' ;;
  *) exit 1 ;;
esac
GH
chmod +x "$work/bin/gh"

cd "$work/door"
diagram=DoorSm.plantuml
generated=DoorSm.cs
remote="$work/remote.git"
git init --bare -q "$remote"
git init -q -b main
git remote add origin "$remote"
"$ess" new > "$work/new.log" 2>&1 || { cat "$work/new.log" >&2; fail "new"; }
grep -F 'StateSmith is ready.' "$work/new.log"
test -n "$(find "$ESS_HOME" -type f -name ss.cli -perm -100 -print)"
for file in "$diagram" "$generated" DoorSm.md DoorSm.sim.html; do test -s "$file"; done
"$ess" git > "$work/git.log"
grep -F 'Pushed to GitHub.' "$work/git.log"
"$ess" git > "$work/git.log"
grep -F 'Nothing new.' "$work/git.log"
base_main=$(git -C "$remote" rev-parse refs/heads/main)
base_pages=$(git -C "$remote" rev-parse refs/heads/gh-pages)
cp "$generated" "$work/first.cs"
sed 's/\[\*\] --> Off/[*] --> On/' "$diagram" > "$work/good"
sed 's/\[\*\] --> Off/[*] --> Off #brown/' "$diagram" > "$work/bad"
grep -qF '[*] --> On' "$work/good"
grep -qF '[*] --> Off #brown' "$work/bad"

"$ess" watch </dev/null > "$watch_log" 2>&1 &
watch_pid=$!
wait_for 'watch does its first make' grep -qF 'Nothing new.' "$watch_log"
noticed_good() {
  grep -Eq '[0-9]{2}:[0-9]{2}:[0-9]{2}  DoorSm\.plantuml' "$watch_log" && return 0
  cp "$work/good" "$work/edit" && mv "$work/edit" "$diagram" || fail 'save good edit'
  return 1
}
saved_good() {
  good_main=$(git -C "$remote" rev-parse refs/heads/main) &&
    good_pages=$(git -C "$remote" rev-parse refs/heads/gh-pages) &&
    [ "$good_main" != "$base_main" ] && [ "$good_pages" != "$base_pages" ]
}
wait_for 'watch sees a good diagram edit' noticed_good
wait_for 'watch pushes the good diagram and updated page' saved_good
git -C "$remote" show "$good_main:$diagram" > "$work/pushed"
cmp -s "$work/good" "$work/pushed" || fail 'remote has the good edit'
cmp -s "$work/first.cs" "$generated" && fail 'good edit did not change the generated code'
cp "$generated" "$work/good.cs"

mv "$work/bad" "$diagram"
wait_for 'watch rejects a broken edit' grep -qF 'Nothing was saved to git.' "$watch_log"
grep -F 'no viable alternative' "$watch_log"
stop_watch
cmp -s "$work/good.cs" "$generated" || fail 'broken edit changed generated code'
[ "$(git rev-parse HEAD)" = "$good_main" ] || fail 'broken edit made a local commit'
[ "$(git -C "$remote" rev-parse refs/heads/main)" = "$good_main" ] || fail 'broken edit was pushed'
[ "$(git -C "$remote" rev-parse refs/heads/gh-pages)" = "$good_pages" ] || fail 'broken edit changed pages'
[ "$(git status --porcelain)" = ' M DoorSm.plantuml' ] || fail 'broken edit did not remain unstaged'
printf '%s\n' 'pass: watch saved the good edit and left the broken edit unstaged'

sh "$scripts/smoke.sh" "$ess"
[ ! -s "$GH_CALLS" ] || fail 'local Git unexpectedly attempted to use gh'

mkdir "$work/no-origin"
cp "$work/good" "$work/no-origin/$diagram"
(
  cd "$work/no-origin"
  "$ess" git > "$work/git-offline.log"
  grep -F 'gh is not logged in.' "$work/git-offline.log"
  git rev-parse --verify HEAD >/dev/null
  test -z "$(git remote)"
)
test "$(cat "$GH_CALLS")" = "$(printf '%s\n' --version 'auth status')" || fail 'logged-out git attempted more than an auth check'
: > "$GH_CALLS"

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) asset=ess-osx-arm64.tar.gz ;;
  Darwin-x86_64) asset=ess-osx-x64.tar.gz ;;
  Linux-*) printf '%s\n' 'skip: macOS install needs a native Mac'; exit 0 ;;
  *) fail 'unsupported smoke host' ;;
esac
mkdir "$work/dist"
test "$(basename "$ess")" = ess
tar -czf "$work/dist/$asset" -C "$(dirname "$ess")" ess
ESS_BASE_URL="file://$work/dist" ESS_INSTALL_DIR="$work/installed" \
  sh "$scripts/../install.sh" > "$work/install.log" 2>&1 || { cat "$work/install.log" >&2; fail 'offline install'; }
cat "$work/install.log"
grep -F "First add ess to your PATH:  export PATH=\"$work/installed:\$PATH\"" "$work/install.log"
test -x "$work/installed/ess"
cmp -s "$ess" "$work/installed/ess" || fail 'installed bytes differ from the published binary'
test "$("$work/installed/ess" --version)" = "$("$ess" --version)"
test "$(cat "$GH_CALLS")" = 'auth status' || fail 'offline install tried a gh download'
printf '%s\n' 'pass: local install is executable, byte-identical and prints the PATH hint'
