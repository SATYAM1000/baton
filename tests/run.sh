#!/bin/bash
# Tests for bin/baton. Uses a throwaway HOME and a fake `claude`, so no real
# account, keychain entry or config is touched.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PASS=0 FAIL=0

ok() { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  \033[31m✗ %s\033[0m\n    %s\n' "$1" "${2:-}"; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "failed: $2"; fi; }

setup() {
  T=$(mktemp -d "${TMPDIR:-/tmp}/baton-test.XXXXXX")
  export HOME="$T/home" BATON_HOME="$T/home/.baton"
  export TMPDIR="$T/tmp"
  mkdir -p "$HOME/.claude/projects/p1" "$T/fakebin" "$TMPDIR"
  echo '{"from":"main"}' >"$HOME/.claude/history.jsonl"
  echo '{}' >"$HOME/.claude/settings.json"
  # Fake claude: reports the config dir and args; `auth status` reads a marker.
  cat >"$T/fakebin/claude" <<'EOF'
#!/bin/sh
cfg="${CLAUDE_CONFIG_DIR-unset}"
if [ "$1 $2" = "auth status" ]; then
  d="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  [ -f "$d/.fake-hang" ] && sleep 30
  if [ -f "$d/.fake-login" ]; then
    printf '{"loggedIn":true,"email":"%s","subscriptionType":"max","loginExpiresAt":"2099-01-01T00:00:00Z"}\n' "$(cat "$d/.fake-login")"
  else echo '{"loggedIn":false}'; fi
  exit 0
fi
if [ "$1 $2" = "auth logout" ]; then exit 0; fi
if [ "$1 $2" = "auth login" ]; then
  d="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  [ -n "${FAKE_LOGIN_HANG:-}" ] && { echo $$ >"$FAKE_LOGIN_HANG"; sleep 30; exit 1; }
  [ -n "${FAKE_LOGIN_EMAIL:-}" ] && echo "$FAKE_LOGIN_EMAIL" >"$d/.fake-login"
  exit 0
fi
if [ "$1" = nested ]; then exec claude inner; fi # a session that starts claude itself
printf 'CFG=%s\n' "$cfg"; printf 'UMASK=%s\n' "$(umask)"; for a in "$@"; do printf 'ARG=[%s]\n' "$a"; done
EOF
  chmod +x "$T/fakebin/claude"
  export PATH="$T/fakebin:/usr/bin:/bin:/usr/sbin:/sbin"
  unset CLAUDE_CONFIG_DIR BATON_ACCOUNT BATON_CLAUDE
  baton() { "$ROOT/bin/baton" "$@"; }
}
teardown() { rm -rf "$T"; }

echo "baton tests"
setup

out=$(baton list 2>&1)
check "fresh home lists only main" '[ "$(baton list --fast | wc -l | tr -d " ")" = 1 ] && echo "$out" | grep -q main'

baton add work --no-login >/dev/null
check "add creates the account folder" '[ -d "$HOME/.claude-accwork" ]'
check "add shares projects/" '[ -L "$HOME/.claude-accwork/projects" ] && [ -d "$HOME/.claude-accwork/projects/p1" ]'
check "add shares history.jsonl" '[ "$(readlink "$HOME/.claude-accwork/history.jsonl")" = "$HOME/.claude/history.jsonl" ]'
check "add skips files main does not have" '[ ! -e "$HOME/.claude-accwork/CLAUDE.md" ]'

check "add refuses a duplicate" '! baton add work --no-login 2>/dev/null'
check "add refuses path-like names" '! baton add ../evil --no-login 2>/dev/null && [ ! -e "$HOME/evil" ]'
check "add refuses main" '! baton add main --no-login 2>/dev/null'

# An account made before Baton, with its own history: merged in and backed up.
mkdir -p "$HOME/.claude-accold/projects/p2"
echo '{"from":"old"}' >"$HOME/.claude-accold/history.jsonl"
baton sync >/dev/null
check "sync merges an old account's sessions" '[ -d "$HOME/.claude/projects/p2" ] && [ -L "$HOME/.claude-accold/projects" ]'
check "sync appends old history" 'grep -q old "$HOME/.claude/history.jsonl" && grep -q main "$HOME/.claude/history.jsonl"'
check "sync keeps a backup" 'ls -d "$HOME"/.claude-accold/.pre-share-backup-*/projects >/dev/null 2>&1'

baton use work >/dev/null
check "use writes the active file" '[ "$(cat "$HOME/.claude-active")" = work ]'
check "exec runs on the active account" 'baton exec | grep -qx "CFG=$HOME/.claude-accwork"'

baton use main >/dev/null
check "main runs with CLAUDE_CONFIG_DIR unset" '[ "$(CLAUDE_CONFIG_DIR=/x baton exec | head -1)" = CFG=unset ]'

echo 1 >"$HOME/.claude-active"
check "legacy active '1' means main" '[ "$(baton active)" = main ]'
echo gone >"$HOME/.claude-active"
check "a missing active account stops claude, never runs main" '! baton exec >/dev/null 2>&1 && baton exec 2>&1 | grep -q "does not exist"'
check "a missing BATON_ACCOUNT stops claude" '! BATON_ACCOUNT=nope baton exec >/dev/null 2>&1'
check "list still works with a missing active account" 'baton list --fast | grep -q main'

check "use refuses an unknown account" '! baton use nope 2>/dev/null && [ "$(cat "$HOME/.claude-active")" = gone ]'
baton use work >/dev/null; baton use >/dev/null
check "use with no name moves to the next" '[ "$(cat "$HOME/.claude-active")" = main ]'

out=$(baton run work -p "two words" --flag)
check "run passes args through intact" 'echo "$out" | grep -qx "ARG=\[two words\]" && echo "$out" | grep -qx "ARG=\[--flag\]"'
check "run on unknown account fails" '! baton run nope 2>/dev/null'
check "BATON_ACCOUNT overrides for one run" '[ "$(BATON_ACCOUNT=work baton exec | head -1)" = "CFG=$HOME/.claude-accwork" ]'

# Shim: installed `claude` must find the real one, not itself.
baton install >/dev/null
check "install puts baton and the shim in place" '[ -x "$BATON_HOME/bin/baton" ] && [ -x "$BATON_HOME/bin/claude" ]'
check "install adds PATH to .zshrc once" 'baton install >/dev/null; [ "$(grep -c "# baton" "$HOME/.zshrc")" = 1 ]'
check "shim runs the real claude, not itself" '[ "$(PATH="$BATON_HOME/bin:$PATH" BATON_ACCOUNT=work claude | head -1)" = "CFG=$HOME/.claude-accwork" ]'

mkdir -p "$T/brewbin" "$T/brewhome" && ln -s "$ROOT/bin/baton" "$T/brewbin/baton" && cp "$T/fakebin/claude" "$T/brewbin/claude"
check "install through a symlinked baton copies the shim, not a neighbouring claude" 'BATON_HOME="$T/brewhome" "$T/brewbin/baton" install >/dev/null && grep -q "Baton shim" "$T/brewhome/bin/claude" && [ ! -L "$T/brewhome/bin/baton" ]'

# Login status
echo "me@main.test" >"$HOME/.claude/.fake-login"
echo "me@work.test" >"$HOME/.claude-accwork/.fake-login"
json=$(baton list --json)
check "list --json is valid JSON" 'osascript -l JavaScript -e "JSON.parse(\$.NSString.alloc.initWithDataEncoding(\$.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile, 4).js).length" <<<"$json" >/dev/null 2>&1'
check "list --json reports logins" 'echo "$json" | grep -q "me@work.test" && echo "$json" | grep -q "\"loggedIn\": false"'
check "list shows logged in and out" 'baton list | grep -q "logged in" && baton list | grep -q "logged out"'

# MCP sync: adds missing, keeps existing, keeps other keys, file stays 0600.
cat >"$HOME/.claude.json" <<'EOF'
{"mcpServers":{"figma":{"command":"npx","args":["a"]},"shared":{"command":"main-version"}},"x":1}
EOF
cat >"$HOME/.claude-accwork/.claude.json" <<'EOF'
{"mcpServers":{"shared":{"command":"work-version"}},"oauthAccount":{"emailAddress":"w@x"},"nullable":null,"n":1734000000000}
EOF
chmod 644 "$HOME/.claude-accwork/.claude.json"
out=$(baton sync)
w=$(cat "$HOME/.claude-accwork/.claude.json")
check "sync reports what it added" 'echo "$out" | grep -q "work: added figma"'
check "sync adds a missing server" 'echo "$w" | grep -q "\"figma\""'
check "sync never overwrites a server" 'echo "$w" | grep -q work-version && ! echo "$w" | grep -q main-version'
check "sync keeps other keys, nulls and big numbers" 'echo "$w" | grep -q "w@x" && echo "$w" | grep -q "\"nullable\": null" && echo "$w" | grep -q 1734000000000'
check "sync leaves config private (0600)" '[ "$(stat -f %Lp "$HOME/.claude-accwork/.claude.json")" = 600 ]'
check "second sync changes nothing" 'baton sync | grep -q "work: up to date"'

baton use work >/dev/null
baton remove work --yes >/dev/null
check "remove moves the folder to the Trash" '[ ! -e "$HOME/.claude-accwork" ] && ls -d "$HOME"/.Trash/claude-accwork-* >/dev/null 2>&1'
check "remove leaves shared data alone" '[ -d "$HOME/.claude/projects/p1" ] && [ -f "$HOME/.claude/history.jsonl" ]'
check "remove resets the active account" '[ "$(cat "$HOME/.claude-active")" = main ]'
check "main can't be removed" '! baton remove main --yes 2>/dev/null'

check "doctor runs" 'baton doctor >/dev/null'

# Regressions from the security review
check "list prints nothing on stderr" '[ -z "$(baton list --fast 2>&1 >/dev/null)" ]'

mkdir -p "$T/custombaton"
check "custom BATON_HOME shim does not loop" '( BATON_HOME="$T/custombaton" baton install >/dev/null; cd /; PATH="$T/custombaton/bin:$PATH"; unset BATON_HOME; BATON_ACCOUNT=main perl -e "alarm 5; exec @ARGV" claude ) | grep -qx CFG=unset'
check "a shim copied anywhere is never used as the real claude" 'cp "$ROOT/bin/claude" "$T/fakebin2" 2>/dev/null; mkdir -p "$T/shimdir" && cp "$ROOT/bin/claude" "$T/shimdir/claude" && PATH="$T/shimdir:$PATH" BATON_ACCOUNT=main perl -e "alarm 5; exec @ARGV" "$ROOT/bin/baton" exec | grep -qx CFG=unset'

mkdir -p "$T/linkdir" && ln -s "$ROOT/bin/claude" "$T/linkdir/claude"
check "a symlinked shim is still recognised" 'PATH="$T/linkdir:$PATH" BATON_ACCOUNT=main perl -e "alarm 5; exec @ARGV" "$ROOT/bin/baton" exec | grep -qx CFG=unset'
# A symlink to a big real claude must not be read (it once was: +3 s per start).
mkfile -n 300m "$T/bigclaude.pad" && { cat "$T/fakebin/claude"; } >"$T/bigclaude" && cat "$T/bigclaude.pad" >>"$T/bigclaude" && chmod +x "$T/bigclaude" && rm "$T/bigclaude.pad"
mkdir -p "$T/biglink" && ln -s "$T/bigclaude" "$T/biglink/claude"
s0=$(perl -MTime::HiRes=time -e 'print time'); "$ROOT/bin/baton" doctor >/dev/null 2>&1
PATH="$T/biglink:/usr/bin:/bin:/usr/sbin:/sbin" BATON_ACCOUNT=main "$ROOT/bin/baton" active >/dev/null
ms=$(PATH="$T/biglink:/usr/bin:/bin:/usr/sbin:/sbin" perl -MTime::HiRes=time -e '$s=time; system("'"$ROOT"'/bin/baton", "doctor"); printf "%d", (time-$s)*1000' 2>/dev/null | tail -c 8 | tr -dc 0-9)
check "finding claude never reads the binary (<300 ms)" '[ "${ms:-9999}" -lt 300 ]'
rm -f "$T/bigclaude"

mkdir -p "$HOME/.claude-accro"; chmod 555 "$HOME/.claude-accro"
check "an unwritable account fails fast with a message" 'out=$(perl -e "alarm 5; exec @ARGV" "$ROOT/bin/baton" run ro 2>&1); [ $? -ne 142 ] && echo "$out" | grep -q "can.t write"'
chmod 755 "$HOME/.claude-accro"

before=$(wc -l <"$HOME/.claude/history.jsonl")
mkdir -p "$HOME/.claude-accmig"; printf 'a\nb\nc\n' >"$HOME/.claude-accmig/history.jsonl"
for i in 1 2 3 4; do baton run mig >/dev/null 2>&1 & done; wait
check "parallel migration merges history exactly once" '[ $(( $(wc -l <"$HOME/.claude/history.jsonl") - before )) = 3 ]'

mkdir -p "$T/ext/work2"; ln -s "$T/ext/work2" "$HOME/.claude-accwork2"
check "add refuses a symlinked account folder" '! baton add work2 --no-login 2>/dev/null && [ -z "$(ls -A "$T/ext/work2")" ]'
rm "$HOME/.claude-accwork2"

echo "nologin" >/dev/null
mkdir -p "$HOME/.claude-accapi"; printf '{"loggedIn":true,"subscriptionType":"max","loginExpiresAt":"2099-01-01T00:00:00Z"}' >/dev/null
echo "" >"$HOME/.claude-accapi/.fake-login"
check "list keeps columns when the email is empty" 'baton list 2>&1 | grep "^. api" | grep -q "logged in" && [ -z "$(baton list 2>&1 >/dev/null)" ]'

mkdir -p "$T/dotfiles"; echo '{"mcpServers":{}}' >"$T/dotfiles/claude.json"
mv "$HOME/.claude-accapi" "$HOME/.claude-accdot"; ln -s "$T/dotfiles/claude.json" "$HOME/.claude-accdot/.claude.json"
echo '{"mcpServers":{"fromMain":{"command":"x"}}}' >"$HOME/.claude.json"
baton sync >/dev/null
check "sync writes through a symlinked .claude.json" '[ -L "$HOME/.claude-accdot/.claude.json" ] && grep -q fromMain "$T/dotfiles/claude.json"'

# Sign-in without a terminal, display names
n=$(baton add --porcelain)
check "add with no name picks an id" '[ "$n" = account2 ] && [ -d "$HOME/.claude-accaccount2" ]'
out=$(FAKE_LOGIN_EMAIL=jane.doe@corp.test baton login account2 </dev/null)
check "sign-in names the account from its email" '[ "$(cat "$HOME/.claude-accaccount2/.baton-label")" = jane.doe ] && echo "$out" | grep -q "jane.doe@corp.test"'
check "an account can be used by its display name" '[ "$(baton run Jane.Doe | head -1)" = "CFG=$HOME/.claude-accaccount2" ]'
check "list --json carries the display name" 'baton list --json | grep -q "\"label\": \"jane.doe\""'
n2=$(baton add --porcelain); FAKE_LOGIN_EMAIL=jane.doe@other.test baton login "$n2" </dev/null >/dev/null
check "a second jane.doe gets a distinct name" '[ "$(cat "$HOME/.claude-acc$n2/.baton-label")" = jane.doe-2 ]'
check "rename changes the display name" 'baton rename jane.doe-2 "Jane (personal)" >/dev/null && baton run "jane (personal)" | head -1 | grep -q "$n2"'
check "rename refuses a taken name" '! baton rename "Jane (personal)" jane.doe 2>/dev/null'
check "rename refuses control characters" '! baton rename jane.doe "$(printf "a\tb")" 2>/dev/null'
check "named accounts keep their name after sign-in" 'baton add named --no-login >/dev/null && FAKE_LOGIN_EMAIL=x@y.test baton login named </dev/null >/dev/null && [ ! -e "$HOME/.claude-accnamed/.baton-label" ]'
check "BATON_ACCOUNT takes a display name" '[ "$(BATON_ACCOUNT=Jane.Doe baton exec | head -1)" = "CFG=$HOME/.claude-accaccount2" ]'
check "a claude started inside a session stays on its account" '[ "$(baton active)" = main ] && [ "$(PATH="$BATON_HOME/bin:$PATH" perl -e "alarm 5; exec @ARGV" "$ROOT/bin/baton" run account2 nested | head -1)" = "CFG=$HOME/.claude-accaccount2" ]'
check "__claude prints the real claude, and fails when there is none" '[ "$(baton __claude)" = "$T/fakebin/claude" ] && ! PATH=/usr/bin:/bin HOME="$T/nohome" baton __claude >/dev/null 2>&1'
check "a failed sign-in exits non-zero" '! FAKE_LOGIN_HANG= BATON_CLAUDE=/usr/bin/false baton login named </dev/null >/dev/null 2>&1'

pidf="$T/loginpid"
FAKE_LOGIN_HANG="$pidf" "$ROOT/bin/baton" login account2 </dev/null >/dev/null 2>&1 & bp=$!
for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$pidf" ] && break; sleep 0.2; done
kill -TERM $bp; wait $bp 2>/dev/null; sleep 0.3
check "cancelling a sign-in also stops claude" '[ -s "$pidf" ] && ! kill -0 "$(cat "$pidf")" 2>/dev/null'

pidf2="$T/loginpid2"
( FAKE_LOGIN_HANG="$pidf2" "$ROOT/bin/baton" login account2 </dev/null >/dev/null 2>&1 & sleep 30 ) & parent=$!
for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$pidf2" ] && break; sleep 0.2; done
kill -9 $parent; sleep 2.5
check "a sign-in stops when the app that started it dies" '[ -s "$pidf2" ] && ! kill -0 "$(cat "$pidf2")" 2>/dev/null'

# Usage: recorded by the status line command, reported by list
A2="$HOME/.claude-accaccount2"
rl() { printf '{"model":{},"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":4102444800}}}' "$1" "$2" "$3"; }
out=$(rl 42.4 4102444800 18 | CLAUDE_CONFIG_DIR="$A2" baton statusline --wrap 'grep -c rate_limits; echo "it'\''s mine"')
check "statusline runs the user's own command with the same input" '[ "$out" = "1
it'\''s mine" ]'
check "statusline records the account's usage, privately" '[ -s "$A2/.baton-usage.json" ] && [ "$(stat -f %Lp "$A2/.baton-usage.json")" = 600 ]'
json=$(baton list --json)
check "list --json reports usage" 'echo "$json" | grep -q "\"pct\": 42" && echo "$json" | grep -q "\"pct\": 18" && echo "$json" | grep -q "\"resetsAt\": 4102444800"'
check "list shows usage" 'baton list | grep "jane.doe " | grep -q "5h 42% · 7d 18%"'
echo '{"cwd":"/x"}' | CLAUDE_CONFIG_DIR="$A2" baton statusline
check "a status line update without limits keeps the last usage" 'grep -q rate_limits "$A2/.baton-usage.json"'
rl 97 1000 18 | CLAUDE_CONFIG_DIR="$A2" baton statusline
check "a window past its reset time counts as empty" 'baton list --json | grep -A3 fiveHour | grep -q "\"pct\": 0"'
check "statusline with no input or command still exits 0" 'baton statusline </dev/null'

# Usage tracking on/off: one statusLine entry in the shared settings.json
S="$HOME/.claude/settings.json"
echo '{"model":"x","statusLine":{"type":"command","command":"cat >/dev/null; echo \"it'\''s $HOME\"","padding":2}}' >"$S"
check "usage tracking starts off" '[ "$(baton usage --status)" = off ]'
baton usage --enable >/dev/null
check "usage --enable turns tracking on and keeps other settings" '[ "$(baton usage --status)" = on ] && grep -q "\"model\": \"x\"" "$S" && grep -q "\"padding\": 2" "$S"'
slcmd() { osascript -l JavaScript -e 'function run(a){return JSON.parse($.NSString.stringWithContentsOfFileEncodingError(a[0],4,null).js).statusLine.command}' "$S"; }
rm -f "$HOME/.claude/.baton-usage.json"
out=$(rl 55 4102444800 5 | sh -c "$(slcmd)")
check "the installed status line records usage and still shows theirs" '[ "$out" = "it'\''s $HOME" ] && grep -q rate_limits "$HOME/.claude/.baton-usage.json"'
mv "$BATON_HOME/bin/baton" "$BATON_HOME/bin/baton.away"
check "if baton is gone, their status line still works" '[ "$(echo "{}" | sh -c "$(slcmd)")" = "it'\''s $HOME" ]'
mv "$BATON_HOME/bin/baton.away" "$BATON_HOME/bin/baton"
check "usage --enable twice changes nothing" 'before=$(cat "$S"); baton usage --enable >/dev/null; [ "$(cat "$S")" = "$before" ]'
baton usage --disable >/dev/null
check "usage --disable puts their status line back exactly" '[ "$(baton usage --status)" = off ] && [ "$(slcmd)" = "cat >/dev/null; echo \"it'\''s \$HOME\"" ] && grep -q "\"padding\": 2" "$S"'
echo '{"model":"x"}' >"$S"; baton usage --enable >/dev/null; baton usage --disable >/dev/null
check "with no status line of their own, disable removes ours" '! grep -q statusLine "$S" && grep -q "\"model\": \"x\"" "$S"'
echo '{broken' >"$S"
check "usage --enable refuses a settings.json it can't read" '! baton usage --enable 2>/dev/null && [ "$(cat "$S")" = "{broken" ]'
echo '{}' >"$S"

# Pass: continue on the next signed-in account that has room
baton use main >/dev/null
rl 100 4102444800 5 | CLAUDE_CONFIG_DIR="$A2" baton statusline
out=$(baton pass -p hi)
check "pass skips an account at its limit" 'echo "$out" | grep -qx "CFG=$HOME/.claude-acc$n2"'
check "pass continues the last session and keeps other args" 'echo "$out" | grep -qx "ARG=\[--continue\]" && echo "$out" | grep -qx "ARG=\[hi\]"'
check "pass makes the new account active" '[ "$(cat "$HOME/.claude-active")" = "$n2" ]'
check "pass to a named account" 'baton pass jane.doe | grep -qx "CFG=$A2" && [ "$(cat "$HOME/.claude-active")" = account2 ]'
check "pass to the current account is refused" '! baton pass jane.doe 2>/dev/null'
check "pass with nobody else signed in says so" 'mkdir -p "$T/solo/.claude" && HOME="$T/solo" baton pass 2>&1 | grep -q "no other signed-in account"'
baton use main >/dev/null

# Robustness
baton add slow --no-login >/dev/null; touch "$HOME/.claude-accslow/.fake-hang"
start=$(date +%s); out=$(BATON_AUTH_TIMEOUT=2 baton list); took=$(( $(date +%s) - start ))
check "a hung account times out instead of hanging list" '[ "$took" -le 6 ] && echo "$out" | grep -q slow'
rm -f "$HOME/.claude-accslow/.fake-hang"

check "claude gets the user's umask, not Baton's private one" '[ "$( (umask 022; baton run slow) | grep UMASK)" = UMASK=0022 ]'
check "new account folders are private (0700)" '[ "$(stat -f %Lp "$HOME/.claude-accslow")" = 700 ]'

mkdir -p "$HOME/.claude-accrace"
for i in 1 2 3 4 5 6; do baton run race >/dev/null 2>"$T/race$i.err" & done; wait
check "parallel first launches link cleanly" '[ -L "$HOME/.claude-accrace/projects" ] && [ -L "$HOME/.claude-accrace/history.jsonl" ] && ! cat "$T"/race*.err | grep -q .'

mkdir -p "$HOME/.claude-acccrash"
lockf "$HOME/.claude-acccrash/.baton.lock" sleep 30 & lp=$!; sleep 0.3; kill -9 $lp; wait $lp 2>/dev/null
check "a crashed lock holder does not block" 'perl -e "alarm 5; exec @ARGV" "$ROOT/bin/baton" run crash >/dev/null && [ -L "$HOME/.claude-acccrash/projects" ]'

check "list leaves no temp folders" '[ -z "$(ls "$TMPDIR")" ]'
check "names with spaces or slashes are rejected" '! baton add "a b" --no-login 2>/dev/null && ! baton add "a/b" --no-login 2>/dev/null && ! baton use "../x" 2>/dev/null'
check "a stray ~/.claude-accmain is not listed as a second main" 'mkdir -p "$HOME/.claude-accmain" "$HOME/.claude-acc1" && [ "$(baton list --fast | grep -c " main ")" = 1 ]'
check "a symlinked account folder is ignored" 'ln -s /tmp "$HOME/.claude-acclinked" && ! baton list --fast | grep -q linked'

teardown
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
