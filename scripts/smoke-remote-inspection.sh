#!/bin/sh
set -eu

ess=${1:?usage: scripts/smoke-remote-inspection.sh /path/to/ess}
ess="$(cd "$(dirname "$ess")" && pwd)/$(basename "$ess")"
real_git="$(command -v git)"
case "$real_git" in /*) test -x "$real_git" ;; *) echo 'FAIL: need an absolute Git executable'; exit 1 ;; esac
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS SSH_AUTH_SOCK
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" GH_CONFIG_DIR="$work/gh" ESS_HOME="$work/ess"
export GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1 GIT_CEILING_DIRECTORIES="$work" LC_ALL=C
export ESS_GUARD_REAL_GIT="$real_git" ESS_GUARD_CALLS="$work/git-calls" ESS_GUARD_GH_CALLS="$work/gh-calls"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$GH_CONFIG_DIR" "$work/bin" "$work/hooks" "$work/templates"
"$real_git" config --file "$GIT_CONFIG_GLOBAL" user.name smoke
"$real_git" config --file "$GIT_CONFIG_GLOBAL" user.email smoke@example.invalid
"$real_git" config --file "$GIT_CONFIG_GLOBAL" credential.helper ''
"$real_git" config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$work/hooks"
"$real_git" config --file "$GIT_CONFIG_GLOBAL" init.templateDir "$work/templates"
cat > "$work/bin/git" <<'GIT'
#!/bin/sh
case "$*" in
  remote)
    case "$ESS_GUARD_MODE" in
      fail-empty) exit 31 ;;
      fail-stderr) printf '%s\n' 'synthetic remote inspection failure' >&2; exit 31 ;;
      fail-origin) printf '%s\n' origin; exit 31 ;;
      fail-blank) printf '  \n'; exit 31 ;;
      real) exec "$ESS_GUARD_REAL_GIT" "$@" ;;
    esac ;;
  '--version'|'rev-parse --show-prefix'|'config user.email'|'add -A'|'status --porcelain'|'commit -m ess: save'|'rev-parse --verify HEAD'|'ls-tree -r -z HEAD')
    exec "$ESS_GUARD_REAL_GIT" "$@" ;;
esac
printf '%s\n' "$*" >> "$ESS_GUARD_CALLS"
exit 31
GIT
cat > "$work/bin/gh" <<'GH'
#!/bin/sh
printf '%s\n' "$*" >> "$ESS_GUARD_GH_CALLS"
case "$*" in --version) printf '%s\n' 'gh synthetic offline recorder'; exit 0 ;; *) exit 1 ;; esac
GH
chmod +x "$work/bin/git" "$work/bin/gh"

fail() {
  printf 'FAIL: remote inspection %s: %s\n' "$name" "$*" >&2
  cat "$work/output" "$ESS_GUARD_CALLS" "$ESS_GUARD_GH_CALLS" >&2
  exit 1
}

for name in fail-empty fail-stderr fail-origin fail-blank alternate case padded prefix whitespace; do
  project="$work/$name"
  bare="$work/$name.git"
  mkdir "$project"
  "$real_git" -C "$project" init -q -b main
  "$real_git" init --bare -q -b main "$bare"
  printf '%s\n' 'synthetic local-only readme' > "$project/README.md"
  mode="$name"
  warning='Could not inspect Git remotes.'
  case "$name" in
    fail-origin) "$real_git" -C "$project" remote add origin "$bare" ;;
    alternate) "$real_git" -C "$project" remote add backup "$bare"; mode=real ;;
    case) "$real_git" -C "$project" remote add Origin "$bare"; mode=real ;;
    padded) "$real_git" -C "$project" config --local --add 'remote. origin .url' "$bare"; mode=real ;;
    whitespace) "$real_git" -C "$project" config --local --add 'remote. .url' "$bare"; mode=real ;;
    prefix)
      "$real_git" -C "$project" remote add backup "$bare"
      "$real_git" -C "$project" remote add origin-backup "$bare"
      mode=real ;;
  esac
  before="$("$real_git" -C "$project" remote)"
  case "$name" in
    fail-origin) [ "$before" = origin ] ;;
    alternate) [ "$before" = backup ] ;;
    case) [ "$before" = Origin ] ;;
    padded) [ "$before" = ' origin ' ] ;;
    whitespace) [ "$before" = ' ' ] ;;
    prefix) [ "$before" = "$(printf '%s\n' backup origin-backup)" ] ;;
    *) [ -z "$before" ] ;;
  esac
  [ "$mode" != real ] || warning='No origin remote configured.'
  : > "$ESS_GUARD_CALLS"
  : > "$ESS_GUARD_GH_CALLS"
  : > "$work/output"
  (
    cd "$project"
    ESS_GUARD_MODE="$mode" PATH="$work/bin:$PATH" "$ess" g > "$work/output" 2>&1
  ) || fail 'ess g failed'
  test ! -s "$ESS_GUARD_CALLS" && test ! -s "$ESS_GUARD_GH_CALLS" || fail 'attempted remote action'
  grep -qF "$warning Your work is saved on this computer." "$work/output" || fail 'missing named local-save warning'
  test "$("$real_git" -C "$project" show HEAD:README.md)" = 'synthetic local-only readme' || fail 'local commit content'
  test -z "$("$real_git" -C "$project" status --porcelain)" || fail 'uncommitted local work'
  test "$("$real_git" -C "$project" remote)" = "$before" || fail 'remote list changed'
  test -z "$("$real_git" -C "$bare" for-each-ref)" || fail 'local bare remote was changed'
  printf 'pass: remote inspection %s saved locally without remote actions\n' "$name"
done
