#!/usr/bin/env bash
# Tests in a throwaway home folder, against stand-ins for Claude Code and its
# Artifact server. Never touches your real accounts, settings, Keychain or ~/bin.
# Usage: test/run.sh            (add INTEGRATION=1 to also run `claude-account-doctor --deep` on the real setup)
# Needs: bash, jq, python3. No account and no network.
cd "$(dirname "$0")/.." || exit 1
R=$PWD
T=$(mktemp -d /tmp/accounts-test.XXXXXX); T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.claude" "$T/home/bin" "$T/real" "$T/tools" "$T/state" "$T/tmp" "$T/work"
ln -s "$(command -v jq)" "$T/tools/jq"
# The interpreter itself, not `command -v python3`: that can be a version manager's
# stand-in (asdf, pyenv), which does not run on the bare PATH and HOME the tests use.
python=$(python3 -c 'import sys; print(sys.executable)') || { echo "test/run.sh: python3 is on PATH but does not run. Fix that first." >&2; exit 1; }
ln -s "$python" "$T/tools/python3"
printf '#!/bin/sh\nexit 1\n' > "$T/tools/curl"                                                                                      # no network
# shellcheck disable=SC2016   # the fake Keychain's own variables, written literally
printf '#!/bin/sh\n# a Keychain that holds only what a test puts in $FAKE_STATE/keychain\nwhile [ $# -gt 0 ]; do [ "$1" = -s ] && { [ -f "$FAKE_STATE/keychain/$2" ] && cat "$FAKE_STATE/keychain/$2" && exit 0; exit 1; }; shift; done; exit 1\n' > "$T/tools/security"
chmod +x "$T/tools/security" "$T/tools/curl"
cp test/fake-claude "$T/real/claude"; cp test/fake-mcp-server "$T/real/fake-mcp-server"                                              # the "real" Claude Code is the fake
REAL_HOME=$HOME; REAL_PATH=$PATH
export HOME=$T/home TMPDIR=$T/tmp FAKE_STATE=$T/state FAKE_LOG=$T/log
export PATH="$HOME/bin:$T/real:$T/tools:/usr/bin:/bin"
unset CLAUDE_CONFIG_DIR CLAUDE_ACCOUNT_REAL CLAUDE_ACCOUNT_DEPTH CLAUDE_ACCOUNT_FAILOVER CLAUDE_ACCOUNT_THRESHOLD CLAUDE_ACCOUNT_DEBUG XDG_STATE_HOME FAKE_OUT_OF_QUOTA
for cmd in claude claude-account publish-artifact claude-account-bridge claude-account-doctor; do ln -s "$R/bin/$cmd" "$HOME/bin/$cmd"; done
echo '{}' > "$HOME/.claude/settings.json"

pass=0; fail=0
chk() { if [ "$2" = "$3" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $1: got [$2] want [$3]"; fi; }
has() { case "$2" in *"$3"*) pass=$((pass+1)) ;; *) fail=$((fail+1)); echo "FAIL $1: [$3] is not in [$(printf '%s' "$2" | head -c 300)]" ;; esac; }
account() {   # account <n> <email>: a signed-in account
  if [ "$1" = 1 ]; then jq -n --arg e "$2" '{oauthAccount: {emailAddress: $e}}' > "$HOME/.claude.json"
  else mkdir -p "$HOME/.claude-$1"; jq -n --arg e "$2" '{oauthAccount: {emailAddress: $e}}' > "$HOME/.claude-$1/.claude.json"; fi
}
suffix() { [ "$1" = 1 ] || printf -- '-%s' "$(printf '%s' "$HOME/.claude-$1" | shasum -a 256 | cut -c1-8)"; }
usage() {  # usage <n> <percent> [resets_at]: fresh usage numbers for an account, so nothing asks for new ones
  printf '{"limits":[{"group":"weekly","kind":"weekly_all","percent":%s,"resets_at":"%s"}]}' "$2" "${3:-2099-01-01T00:00:00.123456+00:00}" > "$TMPDIR/claude-statusline-usage$(suffix "$1").json"
}
login_ends() {  # login_ends <n> <seconds from now | forget>: what the Keychain says about an account's sign-in
  mkdir -p "$FAKE_STATE/keychain"
  if [ "$2" = forget ]; then rm -f "$FAKE_STATE/keychain/Claude Code-credentials$(suffix "$1")"
  else jq -n --argjson t "$(( ($(date +%s) + $2) * 1000 ))" '{claudeAiOauth: {refreshTokenExpiresAt: $t}}' > "$FAKE_STATE/keychain/Claude Code-credentials$(suffix "$1")"; fi
}
ran() { : > "$FAKE_LOG"; "$@" >/dev/null 2>&1; sed -n 1p "$FAKE_LOG"; }      # the first session a command started
where() { ran "$@" | cut -d' ' -f1; }                                        # ... and only its account
pty() { python3 -c 'import os, pty, sys; sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:])))' "$@"; }   # with a terminal, as a person has
call() { "$R/lib/mcp-call" "$@" 2>/dev/null; }
field() { sed -n "$1p" | jq -r "$2"; }
n() { find "$1" -maxdepth 1 -name "$2" 2>/dev/null | wc -l | tr -d ' '; }   # how many entries in a folder match a name

account 1 home@example.com; account 2 second@example.com
usage 1 10; usage 2 40

# --- the guard -----------------------------------------------------------------
g() { printf '%s' "$2" | CLAUDE_CONFIG_DIR="$1" publish-artifact --guard >/dev/null 2>&1; echo $?; }
gm() { printf '%s' "$1" | publish-artifact --guard >/dev/null 2>&1; echo $?; }
X=$HOME/.claude-2
chk guard-publish        "$(g "$X" '{"tool_name":"Artifact","tool_input":{"file_path":"/x.html"}}')" 2
chk guard-publish-slash  "$(g "$X/" '{"tool_name":"Artifact","tool_input":{"action":"publish","type_url":"u"}}')" 2
chk guard-list           "$(g "$X" '{"tool_name":"Artifact","tool_input":{"action":"list"}}')" 0
chk guard-bridge-tool    "$(g "$X" '{"tool_name":"mcp__main__Artifact","tool_input":{"file_path":"/x.html"}}')" 0
chk guard-doc-create     "$(g "$X" '{"tool_name":"mcp__claude_ai_Claude_Docs__batch","tool_input":{"container":{"kind":"project","create":{"name":"x"}}}}')" 2
chk guard-doc-as-text    "$(g "$X" '{"tool_name":"mcp__claude_ai_Claude_Docs__batch","tool_input":{"container":"{\"create\":{\"name\":\"x\"}}"}}')" 2
chk guard-doc-project    "$(g "$X" '{"tool_name":"mcp__claude_ai_Claude_Docs__create","tool_input":{"object":"project"}}')" 2
chk guard-doc-edit       "$(g "$X" '{"tool_name":"mcp__claude_ai_Claude_Docs__batch","tool_input":{"container":{"kind":"project","id":"a"}}}')" 0
chk guard-other-tool     "$(g "$X" '{"tool_name":"Bash","tool_input":{"command":"ls"}}')" 0
chk guard-unreadable     "$(g "$X" 'not json')" 2
chk guard-no-tool-name   "$(g "$X" '{"tool_input":{}}')" 2
chk guard-any-other-dir  "$(g "$HOME/.claude-9" '{"tool_name":"Artifact","tool_input":{"file_path":"/x.html"}}')" 2
chk guard-home-by-path   "$(g "$HOME/.claude" '{"tool_name":"Artifact","tool_input":{"file_path":"/x.html"}}')" 0
chk guard-home-publish   "$(gm '{"tool_name":"Artifact","tool_input":{"file_path":"/x.html"}}')" 0
chk guard-home-garbage   "$(gm 'not json')" 0

# --- the stand-in --------------------------------------------------------------
chk standin-reaches-real "$(claude --version 2>&1)" "9.9.9 (fake Claude Code)"
chk real-is-not-standin  "$(claude-account real)" "$T/real/claude"
chk loop-real-is-standin "$(CLAUDE_ACCOUNT_REAL=$HOME/bin/claude claude --version >/dev/null 2>&1; echo $?)" 127
chk loop-no-real-claude  "$(PATH="$HOME/bin:$T/tools:/usr/bin:/bin" claude --version >/dev/null 2>&1; echo $?)" 127
chk loop-depth-guard     "$(CLAUDE_ACCOUNT_DEPTH=2 claude --version >/dev/null 2>&1; echo $?)" 126
chk depth-reset-for-real "$(ran claude -p hi | cut -d' ' -f2)" "depth=0"
mv "$HOME/bin/claude-account" "$T/claude-account.link"                         # a broken install: the launcher is gone
chk broken-install-runs  "$(claude --version 2>/dev/null)" "9.9.9 (fake Claude Code)"
has broken-install-says  "$(claude --version 2>&1 >/dev/null)" "claude-account is missing"
chk broken-install-home  "$(ran claude -p hi)" "account=1 depth=0 args=-p hi"
mv "$T/claude-account.link" "$HOME/bin/claude-account"
mkdir -p "$T/nojq"; printf '#!/bin/sh\nexit 127\n' > "$T/nojq/jq"; chmod +x "$T/nojq/jq"   # jq is gone or broken
usage 1 90
chk broken-jq-still-runs "$(PATH="$HOME/bin:$T/real:$T/nojq:$T/tools:/usr/bin:/bin" where claude -p hi)" "account=1"
chk bad-threshold-runs   "$(CLAUDE_ACCOUNT_THRESHOLD=lots where claude -p hi)" "account=2"
usage 1 10

# --- picking an account ------------------------------------------------------------
chk pick-home-has-quota  "$(where claude -p hi)" "account=1"
usage 1 90
chk pick-home-is-full    "$(where claude -p hi)" "account=2"
chk pick-threshold       "$(CLAUDE_ACCOUNT_THRESHOLD=95 where claude -p hi)" "account=1"
account 3 third@example.com; usage 3 5
chk pick-least-used      "$(where claude -p hi)" "account=3"
chk pick-subcommand-home "$(claude auth status | jq -r .email)" "home@example.com"
chk pick-one-word-prompt "$(ran claude hello)" "account=1 depth=0 args=hello"
usage 1 95 2020-01-01T00:00:00.123456+00:00                                    # numbers from before the limit reset
chk pick-ignores-reset   "$(where claude -p hi)" "account=1"
usage 1 90; usage 2 20; usage 3 50; login_ends 2 -60                                       # account 2 has the most left, but its sign-in is over
chk pick-skips-ended     "$(where claude -p hi)" "account=3"
has pick-says-ended      "$(claude -p hi 2>&1 >/dev/null)" "account 2 is passed by: its sign-in has ended. Renew it with: claude-account login 2"
has list-says-ended      "$(claude-account list | grep '^. 2 ')" "sign-in ended: claude-account login 2"
has list-marks-the-pick  "$(claude-account list | grep '^\* [0-9]')" "third@example.com"
has list-shows-reset     "$(claude-account list | grep '^. 1 ')" "90%  $(date -r 4070908830 '+%a %H:%M') (in "
has list-says-why        "$(claude-account list | tail -n 1)" "* auto picks account 3: the home account is at 85% or more."
login_ends 2 86400
chk pick-login-still-on  "$(where claude -p hi)" "account=2"
login_ends 2 forget; usage 2 40; usage 3 5
usage 1 10
chk pick-by-number       "$(where claude-account 2 -p hi)" "account=2"
chk pick-no-such-account "$(claude-account 9 -p hi >/dev/null 2>&1; echo $?)" 2
chk pick-no-folder-made  "$([ -e "$HOME/.claude-9" ] && echo made)" ""
chk pick-stays-on-account   "$(CLAUDE_CONFIG_DIR=$HOME/.claude-2 where claude -p hi)" "account=2"
chk pick-account-subcommand "$(CLAUDE_CONFIG_DIR=$HOME/.claude-2 claude auth status | jq -r .email)" "second@example.com"
chk list-shows-accounts     "$(claude-account list | grep -c '^. [0-9]')" 3
has list-names-limits       "$(claude-account list | head -n 1)" "    5H    7D  USED  RESETS"
printf '{"limits":[{"kind":"session","percent":7,"resets_at":null},{"kind":"weekly_scoped","percent":60,"resets_at":"2099-01-01T00:00:00+00:00","scope":{"model":{"display_name":"Fable"}}}]}' > "$TMPDIR/claude-statusline-usage$(suffix 3).json"
has list-model-column       "$(claude-account list | head -n 1)" "    5H    7D  FABLE  USED  RESETS"
has list-model-cells        "$(claude-account list | grep '^. 3 ')" "    7%     -    60%   60%  "
has list-model-blank        "$(claude-account list | grep '^. 2 ')" "     -   40%      -   40%  "
usage 3 5
chk dirs-are-extra-accounts "$(claude-account dirs | wc -l | tr -d ' ')" 2

# --- what a secondary account gets -----------------------------------------------------
line=$(ran claude-account 2 -p hi)
has extra-account-instruction "$line" "--append-system-prompt This session runs on a secondary Claude account"
chk extra-account-flags-last "${line##* --disallowedTools }" "Artifact mcp__main__Artifact(action:delete) mcp__main__Artifact(action:write_db) mcp__main__Artifact(action:reply) mcp__main__Artifact(action:resolve)"
chk home-account-no-flags    "$(ran claude-account 1 -p hi)" "account=1 depth=0 args=-p hi"
chk subcommand-no-flags   "$(ran claude-account 2 doctor)" "account=2 depth=0 args=doctor"
: > "$FAKE_LOG"; claude-account 2 -p hi --append-system-prompt "MINE ONE" --append-system-prompt="MINE TWO" >/dev/null 2>&1
chk callers-prompt-one-flag "$(grep -c -- '--append-system-prompt' "$FAKE_LOG")" 1
chk callers-prompt-kept     "$(grep -c -e '^MINE ONE$' -e '^MINE TWO --disallowedTools Artifact mcp__main__Artifact(action:delete) mcp__main__Artifact(action:write_db) mcp__main__Artifact(action:reply) mcp__main__Artifact(action:resolve)$' "$FAKE_LOG")" 2
has flags-before-dashdash   "$(ran claude-account 2 -p -- -hi)" "--disallowedTools Artifact mcp__main__Artifact(action:delete) mcp__main__Artifact(action:write_db) mcp__main__Artifact(action:reply) mcp__main__Artifact(action:resolve) -- -hi"
cfg=$HOME/.claude-2/.claude.json
chk account-chrome-off       "$(jq -r '.claudeInChromeDefaultEnabled' "$cfg")" "false"
chk account-servers          "$(jq -r '.mcpServers | keys | join(",")' "$cfg")" "chrome,main"
chk account-chrome-is-real   "$(jq -r '.mcpServers.chrome.args | join(" ")' "$cfg")" "-u CLAUDE_CONFIG_DIR $T/real/claude --claude-in-chrome-mcp"
chk account-keeps-its-login  "$(jq -r '.oauthAccount.emailAddress' "$cfg")" "second@example.com"
chk account-shares-settings  "$([ -L "$HOME/.claude-2/settings.json" ] && echo linked)" "linked"

# --- a session that runs out of quota ---------------------------------------------
usage 1 10; usage 2 40; usage 3 50
flags=$(n /tmp 'claude-account-failover.*')
: > "$FAKE_LOG"; out=$(FAKE_OUT_OF_QUOTA="1" pty claude "do it" 2>&1 | tr -d '\r')
has failover-says-so      "$out" "account 1 is out of quota; resuming this session on account 2"
chk failover-two-runs     "$(wc -l < "$FAKE_LOG" | tr -d ' ')" 2
has failover-resumes      "$(sed -n 2p "$FAKE_LOG")" "account=2 depth=0 args=--resume 11111111-2222-3333-4444-555555555555 Continue from where you stopped."
has failover-account-flags   "$(sed -n 2p "$FAKE_LOG")" "--disallowedTools Artifact"
: > "$FAKE_LOG"; FAKE_OUT_OF_QUOTA="1 2 3" pty claude "do it" > "$T/out" 2>&1; rc=$?; out=$(tr -d '\r' < "$T/out")
has failover-dead-end     "$out" "no other account has any left"
chk failover-dead-exit    "$rc" 143
chk failover-each-once    "$(wc -l < "$FAKE_LOG" | tr -d ' ')" 3
chk failover-no-flag-left "$(n /tmp 'claude-account-failover.*')" "$flags"
: > "$FAKE_LOG"; FAKE_OUT_OF_QUOTA="1" claude -p hi >/dev/null 2>&1
chk failover-not-in-print "$(wc -l < "$FAKE_LOG" | tr -d ' ')" 1
: > "$T/outer"                                                                 # inside a session that can move, a print-mode run hits the limit
CLAUDE_ACCOUNT_FAILOVER=$T/outer CLAUDE_ACCOUNT_FAILOVER_OWNER=$$ FAKE_OUT_OF_QUOTA="1" claude -p hi >/dev/null 2>&1
chk nested-print-leaves-flag "$(wc -c < "$T/outer" | tr -d ' ')" 0
chk hook-not-our-claude   "$(CLAUDE_ACCOUNT_FAILOVER=$T/outer CLAUDE_ACCOUNT_FAILOVER_OWNER=999999 FAKE_OUT_OF_QUOTA="1" "$T/real/claude" hi >/dev/null 2>&1; echo "$? $(wc -c < "$T/outer" | tr -d ' ')")" "1 0"
mkdir -p "$T/old"; cp /bin/bash "$T/old/claude"                                # a launcher from before the owner was recorded: found by name
chk hook-by-name          "$(CLAUDE_ACCOUNT_FAILOVER=$T/outer "$T/old/claude" -c 'echo "{\"error\":\"rate_limit\",\"session_id\":\"old-1\"}" | sh -c "claude-account failover-hook; true"; exit 1' >/dev/null 2>&1; echo "$? $(cat "$T/outer")")" "143 old-1"
chk hook-other-errors     "$(: > "$T/outer"; echo '{"error":"overloaded","session_id":"x"}' | CLAUDE_ACCOUNT_FAILOVER=$T/outer CLAUDE_ACCOUNT_FAILOVER_OWNER=$$ claude-account failover-hook; echo "$? $(wc -c < "$T/outer" | tr -d ' ')")" "0 0"
chk hook-outside-launcher "$(echo '{"error":"rate_limit","session_id":"x"}' | claude-account failover-hook >/dev/null 2>&1; echo $?)" 0

# --- adding an account ----------------------------------------------------------------
out=$(FAKE_EMAIL=home@example.com claude-account add 2>&1)
has add-refuses-same      "$out" "which is already account 1"
chk add-signed-out-again  "$(claude-account dirs | wc -l | tr -d ' ')" 2
out=$(FAKE_EMAIL=fourth@example.com claude-account add 2>&1)
has add-new-account       "$out" "Account 4 is fourth@example.com."
chk add-account-is-wired     "$(jq -r '.mcpServers | keys | join(",")' "$HOME/.claude-4/.claude.json")" "chrome,main"
has add-private-window    "$out" "fake login via open-private"
out=$(FAKE_EMAIL=home@example.com claude-account login 3 2>&1)
has login-refuses-same    "$out" "which is already account 1. Account 3 was signed out again."
out=$(FAKE_EMAIL=third@example.com claude-account login 3 2>&1)
has login-renews          "$out" "Account 3 is third@example.com."
has login-private-window  "$out" "fake login via open-private"
chk login-needs-account   "$(claude-account login 7 >/dev/null 2>&1; echo $?)" 2
chk login-not-home        "$(claude-account login 1 >/dev/null 2>&1; echo $?)" 2

# --- the bridge -------------------------------------------------------------------
before=$(n /tmp 'pa.*')
B=$HOME/bin/claude-account-bridge; export CLAUDE_CONFIG_DIR=$HOME/.claude-2
echo '<title>t</title>one' > "$T/work/page.html"
P=$(jq -cn --arg f "$T/work/page.html" '{name:"Artifact",arguments:{file_path:$f}}')
chk bridge-three-tools    "$(call --tools "$B" | jq -r '.tools | sort | join(",")')" "Artifact,ArtifactComments,ArtifactData"
out=$(call "$B" -- "$P" "$P" '{"name":"Bash","arguments":{"command":"true"}}')
U=$(echo "$out" | field 1 '.text | fromjson | .url')
has bridge-new-publish    "$U" "https://claude.ai/artifact/Fake"
chk bridge-same-file      "$(echo "$out" | field 2 '.text | fromjson | "\(.url == "'"$U"'") \(.updated) \(.forced)"')" "true true true"
chk bridge-refuses-others "$(echo "$out" | field 3 '.ok')" "false"
UP=$(jq -cn --arg f "$T/work/page.html" --arg u "$U" '{name:"Artifact",arguments:{url:$u,file_path:$f}}')
RD=$(jq -cn --arg u "$U" '{name:"Artifact",arguments:{action:"read",url:$u}}')
LS=$(jq -cn --arg u "$U" '{name:"Artifact",arguments:{action:"list",scope:"files",url:$u}}')
chk bridge-unread-refused "$(call "$B" -- "$UP" | field 1 '.ok')" "false"
chk bridge-read-then-ok   "$(call "$B" -- "$RD" "$UP" | field 2 '.text | fromjson | "\(.updated) \(.forced)"')" "true true"
chk bridge-refuse-read-ok "$(call "$B" -- "$UP" "$RD" "$UP" | field 3 '.ok')" "true"
mkdir -p "$T/work/deck/img"; echo '<title>d</title>deck' > "$T/work/deck/page.html"; echo png > "$T/work/deck/img/a.png"
ST=$(jq -cn --arg r "$T/work/deck" --arg u "$U" '{name:"Artifact",arguments:{url:$u,root:$r,file_path:($r+"/page.html"),files:{"img/a.png":"img/a.png"}}}')
chk bridge-stages-folder  "$(call "$B" -- "$RD" "$ST" | field 2 '.text | fromjson | .files_written | map(.path) | sort | join(",")')" "img/a.png,page.html"
echo png2 > "$T/work/deck/img/a.png"
chk bridge-file-unseen    "$(call "$B" -- "$RD" "$ST" | field 2 '.ok')" "false"
chk bridge-file-seen      "$(call "$B" -- "$RD" "$LS" "$ST" | field 3 '.text | fromjson | .overwrote | join(",")')" "img/a.png,page.html"
unset CLAUDE_CONFIG_DIR
chk bridge-cleans-up      "$(n /tmp 'pa.*')" "$before"
chk bridge-no-transcripts "$(n "$HOME/.claude/projects" '*tmp-pa-*')" 0

# --- publish-artifact from the shell ------------------------------------------------
echo '<title>s</title>shell' > "$T/work/shell.html"
U2=$(CLAUDE_CONFIG_DIR=$HOME/.claude-2 publish-artifact "$T/work/shell.html" --no-open 2>/dev/null)
has publish-new           "$U2" "https://claude.ai/artifact/Fake"
chk publish-remembers     "$(jq -r --arg f "$T/work/shell.html" '.[$f]' "$HOME/.local/state/publish-artifact/urls.json")" "$U2"
chk publish-same-artifact "$(publish-artifact "$T/work/shell.html" --no-open 2>/dev/null)" "$U2"
chk publish-version-moved "$(jq -r --arg u "$U2" '.[$u].version' "$T/state/artifacts.json")" "2-ab"
chk publish-missing-art   "$(publish-artifact "$T/work/shell.html" --url https://claude.ai/artifact/Nope1 --no-open >/dev/null 2>&1; echo $?)" 1
chk publish-bad-url       "$(publish-artifact "$T/work/shell.html" --url https://example.com/x --no-open >/dev/null 2>&1; echo $?)" 1
chk publish-missing-file  "$(publish-artifact "$T/work/nope.html" >/dev/null 2>&1; echo $?)" 1
rm "$T/work/shell.html"; publish-artifact "$T/work/page.html" --no-open >/dev/null 2>&1
chk publish-forgets-gone  "$(jq -r --arg f "$T/work/shell.html" 'has($f)' "$HOME/.local/state/publish-artifact/urls.json")" "false"
chk publish-cleans-up     "$(n /tmp 'pa.*')" "$before"

# --- install and uninstall, in a second empty home ------------------------------------
H2=$T/home2; mkdir -p "$H2/.claude" "$H2/bin"
printf '{"model":"opus","permissions":{"allow":["Bash(ls)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo mine"}]}]}}\n' > "$H2/.claude/settings.json"
printf '# mine\n' > "$H2/.zshrc"; echo '#!/bin/sh' > "$H2/bin/publish-artifact"
cp "$H2/.claude/settings.json" "$T/settings.orig"; cp "$H2/.zshrc" "$T/zshrc.orig"
inst() { HOME=$H2 SHELL=/bin/zsh PATH="$H2/bin:$T/real:$T/tools:/usr/bin:/bin" "$@" 2>&1; }
out=$(inst ./install)
has install-finishes      "$out" "claude-account add"
chk install-standin       "$(HOME=$H2 PATH="$H2/bin:$T/real:$T/tools:/usr/bin:/bin" claude --version)" "9.9.9 (fake Claude Code)"
chk install-hooks         "$(jq -r '[.hooks.PreToolUse[].hooks[].command, .hooks.StopFailure[].hooks[].command] | join(" | ")' "$H2/.claude/settings.json")" "echo mine | ~/bin/publish-artifact --guard | ~/bin/claude-account failover-hook"
chk install-allow         "$(jq -r '.permissions.allow | join(" ")' "$H2/.claude/settings.json")" "Bash(ls) mcp__main__Artifact"
chk install-shell-alone   "$(cmp -s "$T/zshrc.orig" "$H2/.zshrc" && echo same)" "same"
cp "$H2/.claude/settings.json" "$T/settings.once"; inst ./install >/dev/null
chk install-twice-same    "$(cmp -s "$T/settings.once" "$H2/.claude/settings.json" && echo same)" "same"
inst ./uninstall >/dev/null
chk uninstall-settings    "$(diff <(jq -S . "$T/settings.orig") <(jq -S . "$H2/.claude/settings.json") >/dev/null && echo same)" "same"
chk uninstall-links       "$(cd "$H2/bin" && echo *)" "publish-artifact"
chk uninstall-restores    "$(head -1 "$H2/bin/publish-artifact")" "#!/bin/sh"
out=$(HOME=$H2 SHELL=/bin/zsh PATH="$T/real:$H2/bin:$T/tools:/usr/bin:/bin" ./install 2>&1)   # Claude Code ahead of ~/bin on PATH
# shellcheck disable=SC2016   # the line is written to the shell file literally
has install-path-line     "$(cat "$H2/.zshrc")" 'export PATH="$HOME/bin:$PATH"'
inst ./uninstall >/dev/null
chk uninstall-shell       "$(cmp -s "$T/zshrc.orig" "$H2/.zshrc" && echo same)" "same"

H3=$T/home3; mkdir -p "$H3/.claude" "$H3/bin"; ln -s "$T/real/claude" "$H3/bin/claude"   # Claude Code is a link in ~/bin itself
out=$(HOME=$H3 SHELL=/bin/zsh PATH="$H3/bin:$T/tools:/usr/bin:/bin" ./install 2>&1)
has install-refuses-link  "$out" "is already something else"
chk install-left-claude   "$(readlink "$H3/bin/claude") $(cd "$H3/bin" && echo *)" "$T/real/claude claude"
chk install-left-settings "$([ -e "$H3/.claude/settings.json" ] && echo made)" ""

if [ -n "$INTEGRATION" ]; then   # the real setup: real accounts, a real publish, two small model runs
  HOME=$REAL_HOME PATH=$REAL_PATH TMPDIR=/tmp "$R/bin/claude-account-doctor" --deep >"$T/doctor.out" 2>&1
  chk integration-doctor "$(tail -1 "$T/doctor.out")" "All checks passed."
fi
echo "pass=$pass fail=$fail"; [ $fail -eq 0 ]
