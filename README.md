# claude-account-failover

Account failover for Claude Code: several accounts behind one `claude`
command, for people who run out of quota on one account and do not want their
work scattered across the others.

```console
$ claude
claude-account: account 2 (the home account has used 91%)
...
⚠ Usage limit reached
claude-account: account 2 is out of quota; resuming this session on account 3
```

Each account has its own login. One of them is the home account. The others
are secondary accounts, and they only lend their quota:

| | Home account | Secondary accounts |
|---|---|---|
| Login | the normal `~/.claude` | its own, in `~/.claude-2`, `~/.claude-3`, ... |
| Model usage | its own limits | their own limits |
| Settings, skills, plugins, session history | the original | shared with the home account |
| Artifacts | owns them | publish through the home account |
| The Chrome extension | signed in here | drive the browser through the home account |
| Connectors (Slack and so on) | its own | connect each one once |

So `claude` starts on an account that has quota, a session that runs out
carries on from another account, and whichever account did the work, the home
account owns what it published. No proxy sits in the traffic path, and no
second browser profile is needed.

Requires macOS, `jq`, `python3` and Claude Code. Tested on Claude Code 2.1.332
to 2.1.337.

## Install

Three steps.

### 1. The commands and the hooks

```bash
./install
```

This links five commands into `~/bin`, adds two hooks and one allow rule to
`~/.claude/settings.json`, and runs the doctor. One of the commands is a
stand-in named `claude`. It must come before the real Claude Code on `PATH`;
the installer adds a marked line to your shell file only when it does not.
Running it again changes nothing.

### 2. A second account

```bash
claude-account add
```

This signs the next account in. The sign-in opens in a private browser window,
so it cannot pick up the account your normal window is signed in to. If you
sign in as an account you already have, the command signs it out again and
says so.

### 3. Whatever that account needs

- MCP servers that use OAuth: run `/mcp` once in a session on the new account.
- Connectors: open [claude.ai](https://claude.ai/customize/connectors) in a
  private window, signed in as the new account, and connect each one. A
  connector attaches to the account of the browser window, not to the session
  that asked for it.

Then check the whole setup:

```bash
claude-account doctor
```

## Use

```bash
claude                    # the account with quota left
claude-account 1          # the home account, whatever its usage
claude-account 2          # an account by number
claude-account list       # every account, who it is and how used it is
claude-account login 2    # sign account 2 in again when its sign-in has ended
```

`claude` stays on the home account until that account has used 85% of any of
its limits, then starts on the account that has used least. Subcommands
(`claude auth`, `claude mcp`, ...) always go to the home account. Inside a
session on a secondary account, a `claude` that the session starts stays on
that account; inside a home-account session it is picked afresh.

`claude-account list` shows that choice before you make it. It prints one row
per account, one column per limit, the highest of them as `USED`, and when that
limit resets. A `*` marks the account `claude` would start on, and the last
line says why:

```console
$ claude-account list
  #  ACCOUNT                   5H    7D  FABLE  USED  RESETS
  1  you@example.com (home)   41%   88%    92%   92%  Sun 15:00 (in 1d 23h)
* 2  you+2@example.com        12%   35%    48%   48%  Tue 15:00 (in 3d 23h)
  3  you+3@example.com         0%   61%    70%   70%  Wed 15:00 (in 4d 23h)

* auto picks account 2: the home account is at 85% or more.
```

A model column, such as `FABLE`, appears when any account has a weekly limit
of its own for that model.

Usage numbers from before a limit reset do not count. An account whose
sign-in has ended is passed by, with one line that says how to renew it. If
the pick fails for any reason, `claude` starts on the home account.

When a turn ends on a usage limit, the session closes and starts again on
another account, with the same history and a prompt to continue. You see one
line saying so. If no account has quota left, it prints the `claude --resume`
command for later.

On a secondary account, ask the session to publish as usual. It uses the
Artifact tool named `mcp__main__Artifact`, and its browser tools are named
`mcp__chrome__*`. From a shell, `publish-artifact page.html` publishes one
HTML file as the home account; run it again on the same file to update the
same artifact.

## How it works

Whoever makes a request to claude.ai owns the result. So a secondary account
never makes those requests. Claude Code can run as an MCP server, and it can
run its Chrome tools as one too; a secondary account's session starts both as
the home account and calls them. Six pieces do the work:

- **`claude`** is a stand-in on `PATH` that runs `claude-account auto`. A
  shell function would only cover what you type. A stand-in also covers
  scripts, terminal managers and agents that start Claude Code. It refuses to
  run if it reaches itself instead of the real program, and if `claude-account`
  is missing it runs the real program, so a broken install does not take
  `claude` away.
- **`claude-account`** picks the account from the usage numbers Claude Code's
  `/usage` reads, sets `CLAUDE_CONFIG_DIR`, and runs the real Claude Code,
  found as the first `claude` on `PATH` that is not the stand-in. For an extra
  account it first links the home account's folder into the account's own,
  copies the MCP servers, adds the `chrome` and `main` servers, and turns the
  built-in Chrome and Artifact tools off. It tells the session so with
  `--append-system-prompt`; one you pass yourself is kept and added to it.
- **`claude-account-bridge`** is the `main` server. It starts `claude mcp
  serve` as the home account and passes through Artifact, ArtifactComments and
  ArtifactData, nothing else. That server forgets everything between calls, so
  the bridge remembers which versions and files the session has read, listed
  or written, and lets an update through only when the live copy is one of
  them. It also copies a publish's folder of files into its own temporary
  folder, because the server refuses a publish that names a folder.
- **The guard** is a `PreToolUse` hook, `publish-artifact --guard`. On any
  config folder other than `~/.claude` it blocks a publish with the built-in
  Artifact tool and the creation of a Claude Doc, and tells the session what
  to use instead. A call it cannot read is blocked, not let through.
- **The failover** is a `StopFailure` hook, `claude-account failover-hook`.
  Claude Code runs it when a turn ends on an API error. On `rate_limit` it
  notes the session id and stops the Claude Code that `claude-account`
  started, and no other. `claude-account` is still running underneath and
  resumes that session on another account.
- **The allow rule** is `mcp__main__Artifact` in `permissions.allow`, so a
  second account can always publish, read and list through the bridge. In
  auto mode, Claude Code's classifier reviews every call that no rule covers,
  and it blocked 4 of the first 8 bridge calls. A call that matches an allow
  rule is resolved before the classifier sees it ([how auto mode evaluates actions](https://code.claude.com/docs/en/permission-modes#how-auto-mode-evaluates-actions)).
  Because those calls skip review, `claude-account` also starts a second
  account with deny rules for the tool's `delete`, `write_db`, `reply` and
  `resolve` actions: do those on the home account. ArtifactComments and
  ArtifactData have no allow rule and keep the review. The home account has
  no `main` server, so there the rule matches nothing.

The `chrome` server is `claude --claude-in-chrome-mcp`, run as the home
account, because the Chrome extension is signed in to one account and shows
its browser only to that account.

## Options

| Setting | Default | Meaning |
|---|---|---|
| `CLAUDE_ACCOUNT_THRESHOLD` | `85` | The percentage at which `claude` leaves the home account |
| `CLAUDE_ACCOUNT_DEBUG` | unset | A file the failover hook writes one line to each time it runs |
| `publish-artifact --url <link>` | remembered per file | Update this artifact instead of the remembered one |
| `publish-artifact --description`, `--icon` | none, `page` | Used on the first publish |
| `publish-artifact --no-open` | opens the page | Print the link only |

`publish-artifact` remembers each file's artifact in
`~/.local/state/publish-artifact/urls.json` and forgets files that are gone.
An update replaces the live page; edits made on the page itself are not
merged.

## Doctor

Something not working, or Claude Code just updated?

```bash
claude-account doctor          # a few seconds, no model, publishes nothing
claude-account doctor --deep   # also republishes a test page and runs two small model checks
```

It checks that each account's folder is signed in as a different account, that
the guard blocks and allows the right calls, that the hooks, the allow rule,
the links and each account's servers are in place, that `claude` on `PATH` is
the stand-in and reaches the real program, that the bridge answers as the home
account, and that the Chrome server sees a browser. It exits non-zero if
something needs fixing, and says what.

The first `--deep` run publishes a small page named Account Doctor Page on the
home account. Later runs update that page. The stamped copy it publishes is
kept in `~/.local/state/claude-account-failover`, not in this repo.

## Uninstall

```bash
./uninstall
```

This removes the links, the two hooks, the allow rule and the shell line, and
puts back any command the installer moved aside. It does not sign an account
out or delete an account's folder; it prints the command for that. Until you
do, a session started with `CLAUDE_CONFIG_DIR` set by hand can own artifacts
again.

## Limits

- A new Claude Doc needs a home-account session. Docs are made through a
  connector, and a connector belongs to an account.
- Connectors are per account. Each account connects each one once.
- Slides and pages with image files were tested through the bridge. Dashboards
  and the other artifact types use the same path and were not.
- A session moves only when a turn ends on a rate limit, by restarting and
  resuming. It does not switch in place, and print mode (`-p`) does not move.
  The resumed session uses your default model, not flags from the first
  launch.
- A secondary account's own login cannot read the home account's artifacts.
  Its sessions read through the bridge.
- Remote Control sessions belong to the account that started them.
- A first argument that is one bare lowercase word is taken as a subcommand,
  so `claude hello` goes to the home account with no account picked.
- In tmux, the pane's process is `bash`, not `claude`. The launcher stays in
  front of Claude Code for the whole session, and tmux names a pane after the
  leader of its foreground process group. A format or a plugin that matches
  `pane_current_command` against `claude` stops matching. Match `bash` too,
  together with the pane title, which Claude Code starts with `✳ `:

  ```tmux
  set -g automatic-rename-format '#{?#{&&:#{m/r:^(claude|bash)$,#{pane_current_command}},#{m:✳ *,#{pane_title}}},#{s/✳ //:pane_title},#{pane_current_command}}'
  ```
- macOS only: the logins are read from the Keychain.
- Tested with Claude Code installed as a native program. An npm install runs
  as `node`; the failover finds Claude Code by its parent, not its name, but
  that was tested only with a stand-in.
- It leans on two things Anthropic does not document: `CLAUDE_CODE_ARTIFACT=1`
  for the MCP server, and the `--claude-in-chrome-mcp` entry point. A release
  can change either. The doctor tells you when one has.
- Tested with two real accounts in one organization. More accounts, and an
  account from another organization, were tested only with a stand-in for
  Claude Code.

## What it does with your logins

It never copies, moves or stores a login. To pick an account it reads each
account's access token from the Keychain and sends it to one place:
Anthropic's usage endpoint, the request `/usage` makes. From the same entry it
reads the date the sign-in ends. Usage numbers are kept in `$TMPDIR` for a
minute. Whether you may run more than one account is between you and your
plan's terms.

## Testing

The suite runs in a throwaway home folder against stand-ins for Claude Code
and its Artifact server. It never touches your real accounts, settings,
Keychain or `~/bin`, and it needs nothing but bash, jq and python3: no account
and no network.

```bash
test/run.sh
```

Ensure the last line reads `fail=0`. Set `INTEGRATION=1` to also run
`claude-account doctor --deep` against your real setup, which publishes a test
page and starts real sessions on a secondary account.

## Why this one?

There are other tools for several Claude accounts, and good ones, as of
December 2026. [claude-swap](https://github.com/realiti4/claude-swap) swaps
the live login under a running session, switches before a limit, and has a
usage dashboard. [cswap-pin](https://github.com/codeslake/cswap-pin) adds to
it by keeping artifacts, Chrome and connectors on one account.
[aswap](https://github.com/BlackHole1/aswap) gives each account its own Chrome
profile. [artifact-helper](https://github.com/tyrantkhan/artifact-helper)
publishes artifacts from sessions that have no Artifact tool. This one makes
three bets:

- **Nothing sits in the traffic path.** Keeping artifacts and Chrome on one
  account is done by asking that account's own Claude Code to do the work, not
  by a proxy that decrypts and rewrites requests.
- **One account owns everything, and a guard holds that line.** The other
  accounts cannot publish as themselves, however their session was started.
- **It works for whatever starts `claude`.** The stand-in on `PATH` covers
  scripts and terminal managers, not only the shell you type in.

What it gives up: claude-swap's switch is seamless and this one restarts the
session; cswap-pin also covers connectors, Docs and Remote Control, and this
one cannot without a proxy.