#!/usr/bin/env bash
# branch-tests.sh - tests for the local-branch create + auto-merge feature
# (v0.0027/v0.0028) and the v0.0029 remote branch operations (push-branch,
# merge-remote, create --push).
#
# Covers, without any real build, VM start, network access or real install:
#   * --branch-list: plain text + JSON (empty state, local+remote lists, sorted,
#     schema/JSON validation, read-only: no branch repo/lock/state written,
#     remote-failure handling, --json validation);
#   * --create-branch: remote base, default base (M2TW_BRANCH), local base,
#     explicit origin/NAME (forces the remote branch), local-wins-over-remote
#     base resolution, branch tip, NO upstream tracking, duplicate local/remote
#     refusals, invalid names, missing base, best-effort remote duplicate check
#     when the remote is unreachable, origin refs unchanged, M2TW_BRANCH_REPO
#     custom/default paths;
#   * --merge-into/--merge: clean multi-source content, fast-forward allowed,
#     already-up-to-date, duplicate sources, remote sources (local first /
#     origin/NAME forces remote), conflict rollback after an earlier clean
#     source (target tip/tree unchanged, no leftover worktree, no conflict
#     markers, clean branch repo, target still mergeable), missing/remote-only
#     target refused, source == target refused, no sources refused, missing
#     source, missing git identity, lock busy (exit 75), merge needs no remote,
#     and a merged local branch can be merged further / used as a source;
#   * one-step --create-branch NAME [--from BASE] [--merge SOURCE ...] (v0.0028):
#     local/remote/origin sources, CLI order, fast-forward + merge commits,
#     already-up-to-date, identical-string dedupe vs origin/NAME + NAME,
#     byte-identical no-merge output, atomic conflict (new branch deleted again,
#     exit 4, "new branch was removed and NOTHING was changed", no worktree/
#     markers/ref changes/origin writes, base + sources untouched), missing or
#     unresolvable base/source (exit 4, branch never created, "not created"
#     hint), self-source exit 2 before repo/lock/name checks, remote-name
#     collision with origin/NEW, origin/NEW missing (exit 4, not self-merge),
#     lock 75 with no branch, missing identity (even when all merges would be
#     up to date; plain create needs none), --merge usage errors, and
#     --help/env-template wording;
#   * v0.0029 remote operations against a local BARE remote fixture (no network):
#     --push-branch (create remote, fast-forward update, already up to date,
#     local behind / diverged refusal with nothing pushed, rejected push and
#     unreachable remote failures, missing local branch, invalid name, lock 75,
#     no-force refspec + GIT_TERMINAL_PROMPT=0 + only the named branch pushed,
#     no upstream tracking); --create-branch --push (local+remote created at the
#     same tip, create output then push lines, create+merge+push, no --push
#     byte-identical and remote untouched, remote-name collision still applies,
#     rejected push keeps the local branch at its (merged) tip and leaves the
#     remote unchanged); --merge-remote (clean multi-source remote merge with
#     local target created and kept, FF, all-up-to-date, identical-source
#     dedupe, origin/ prefixes stripped, plain name means remote even when a
#     same-named local branch exists, Linux case-sensitive names, remote target
#     missing / source missing / self-source / no sources, local target absent /
#     behind -> FF / ahead-or-diverged -> exit 2 / user-worktree guard,
#     conflict atomic (created local deleted, existing local restored, remote
#     unchanged), rejected target push atomic (created local deleted, existing
#     local restored, retry succeeds), missing identity, lock 75, non-target
#     remote refs unchanged, only the target pushed, no-force refspec, clean
#     worktrees/no temp dirs, and --merge/--push/remote option validation plus
#     v0.0029 --help/env-template wording;
#   * build integration with a fake pipeline: local branch build passes
#     --source <mirror> --branch <local> --ref <local>, mirror comes from
#     M2TW_BRANCH_REPO with HEAD == local tip, works when origin has no such
#     branch and when the remote is unreachable, local branch wins over a
#     same-named remote branch, non-2022 remote branch also gets --ref,
#     --dry-run prints --ref, local --status, local --check-github (reachable
#     origin OK, unreachable origin exit 4);
#   * branch-repository edge cases: an existing EMPTY M2TW_BRANCH_REPO dir
#     (read-only list reports branch_repo_exists=false; create initializes the
#     bare repo in place), an unreadable branch repo (list/create/merge exit 4
#     with "not readable" + "permission denied", never "not a bare git
#     repository"), ref-namespace collisions (exit 2, "branch names form a
#     hierarchy", nothing created), a non-bare M2TW_BRANCH_REPO warning during
#     build/status ("local branches are ignored in this run"), and the local
#     --status header (no GitHub lookup);
#   * bash -n on the launcher, help mentions every new option/env setting, and
#     no leftover .merge-worktree after success or failure.
#
# Nothing outside the mktemp directory is written.  Only local git repositories
# are used as M2TW_REPO_URL.  Run:
#   launcher/tests/branch-tests.sh

set -uo pipefail

TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
LAUNCHER_DIR=$(cd -- "$TEST_DIR/.." >/dev/null 2>&1 && pwd -P)
L="$LAUNCHER_DIR/m2tw-latest-build"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/m2tw-branch-tests.XXXXXX") || {
    printf 'error: cannot create a temporary directory\n' >&2
    exit 3
}
# UNREADABLE_DIR is set while a test has chmod 000 on a branch repository; the
# EXIT trap restores access before removing the temp tree (so cleanup can never
# leave an unreadable directory behind).
UNREADABLE_DIR=""
trap 'if [ -n "${UNREADABLE_DIR:-}" ] && [ -e "$UNREADABLE_DIR" ]; then chmod -R u+rwx -- "$UNREADABLE_DIR" 2>/dev/null || true; fi; rm -rf -- "$TMP"' EXIT

# The tests must not inherit build settings from the user's shell/config.
while IFS= read -r _v; do
    case "$_v" in
        M2TW_*) unset "$_v" ;;
    esac
done < <(compgen -e)
unset _v

# Never launch a real Build Manager window and never consult the real gh CLI.
export M2TW_GUI_CMD="$TMP/no-such-gui"
GH_FAKE="$TMP/no-such-gh"

PASS=0
FAIL=0
OUT="$TMP/out"
: >"$OUT"

pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() {
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n' "$1"
    if [ -s "$OUT" ]; then
        tail -n 12 "$OUT" | sed 's/^/     /'
    fi
}

# --- generic assertions -----------------------------------------------------
expect_eq() { # DESCRIPTION WANTED GOT
    if [ "$2" = "$3" ]; then
        pass "$1"
    else
        fail "$1 (want '$2', got '$3')"
    fi
}

expect_substr() { # DESCRIPTION TEXT SUBSTRING
    case "$2" in
        *"$3"*)
            pass "$1"
            ;;
        *)
            fail "$1 (text '$2' does not contain '$3')"
            ;;
    esac
}

expect_rc() { # DESCRIPTION WANTED_RC COMMAND...
    local desc=$1 want=$2 got
    shift 2
    "$@" >"$OUT" 2>&1
    got=$?
    if [ "$got" -eq "$want" ]; then
        pass "$desc"
    else
        fail "$desc (want exit $want, got $got)"
    fi
}

expect_ok() { # DESCRIPTION COMMAND...
    local desc=$1
    shift
    expect_rc "$desc" 0 "$@"
}

expect_rc_log() { # DESCRIPTION WANTED_RC LOG COMMAND...
    local desc=$1 want=$2 log=$3 got
    shift 3
    "$@" >"$log" 2>&1
    got=$?
    OUT=$log
    if [ "$got" -eq "$want" ]; then
        pass "$desc"
    else
        fail "$desc (want exit $want, got $got)"
    fi
}

expect_grep() { # DESCRIPTION ERE_PATTERN FILE
    if grep -qE -- "$2" "$3" 2>/dev/null; then
        pass "$1"
    else
        fail "$1 (pattern '$2' not found in ${3##*/})"
    fi
}

expect_grep_i() { # DESCRIPTION ERE_PATTERN FILE
    if grep -qiE -- "$2" "$3" 2>/dev/null; then
        pass "$1"
    else
        fail "$1 (pattern '$2' not found in ${3##*/}, case-insensitive)"
    fi
}

expect_grep_fixed() { # DESCRIPTION FIXED_STRING FILE
    if grep -qF -- "$2" "$3" 2>/dev/null; then
        pass "$1"
    else
        fail "$1 (text '$2' not found in ${3##*/})"
    fi
}

expect_no_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -- "$2" "$3" 2>/dev/null; then
        fail "$1 (pattern '$2' found in ${3##*/})"
    else
        pass "$1"
    fi
}

expect_no_grep_i() { # DESCRIPTION PATTERN FILE
    if grep -qi -- "$2" "$3" 2>/dev/null; then
        fail "$1 (pattern '$2' found in ${3##*/}, case-insensitive)"
    else
        pass "$1"
    fi
}

expect_file() { # DESCRIPTION FILE
    if [ -f "$2" ]; then pass "$1"; else fail "$1 (missing file $2)"; fi
}

expect_no_file() { # DESCRIPTION FILE
    if [ -e "$2" ] || [ -L "$2" ]; then fail "$1 ($2 exists)"; else pass "$1"; fi
}

expect_dir() { # DESCRIPTION DIR
    if [ -d "$2" ]; then pass "$1"; else fail "$1 (missing directory $2)"; fi
}

# --- git helpers ------------------------------------------------------------
upstream_refs() { # all refs in $UP, sorted (detects any write to the "remote")
    git -C "$UP" for-each-ref --format='%(refname) %(objectname)' 2>/dev/null | LC_ALL=C sort
}

branch_refs() { # all refs in the local branch repo, sorted
    git -C "$BR" for-each-ref --format='%(refname) %(objectname)' 2>/dev/null | LC_ALL=C sort
}

branch_tip() { # BRANCH -> local branch commit (empty when absent)
    git -C "$BR" rev-parse --verify --quiet "refs/heads/$1^{commit}" 2>/dev/null || true
}

upstream_tip() { # BRANCH -> commit in $UP (empty when absent)
    git -C "$UP" rev-parse --verify --quiet "refs/heads/$1^{commit}" 2>/dev/null || true
}

# --- bare remote fixture helpers (v0.0029 pushes to M2TW_REPO_URL) -----------
remote_refs() { # all refs in the bare remote, sorted
    git -C "$REMOTE_BARE" for-each-ref --format='%(refname) %(objectname)' 2>/dev/null | LC_ALL=C sort
}

remote_refs_except() { # NAME — remote refs other than refs/heads/NAME, sorted
    git -C "$REMOTE_BARE" for-each-ref --format='%(refname) %(objectname)' 2>/dev/null \
        | awk -v r="refs/heads/$1" '$1 != r' | LC_ALL=C sort
}

remote_tip() { # BRANCH -> commit on the bare remote (empty when absent)
    git -C "$REMOTE_BARE" rev-parse --verify --quiet "refs/heads/$1^{commit}" 2>/dev/null || true
}

branch_tree() { # BRANCH -> tree object id
    git -C "$BR" rev-parse --verify --quiet "refs/heads/$1^{tree}" 2>/dev/null || true
}

# local_commit BRANCH FILE CONTENT [MESSAGE] - advance a local branch in the
# branch repo with one commit (fixture setup only; uses a throwaway clone and a
# push to the local branch repo, never to the remote fixture).
local_commit() { # BRANCH FILE CONTENT [MESSAGE]
    local branch=$1 file=$2 content=$3 work rc
    local msg=${4:-"local work on $branch"}
    work=$(mktemp -d "$TMP/lwork.XXXXXX") || return 1
    {
        git clone -q -b "$branch" "$BR" "$work" &&
            git -C "$work" config user.email tests@example.invalid &&
            git -C "$work" config user.name tests &&
            mkdir -p -- "$(dirname -- "$work/$file")" &&
            printf '%s\n' "$content" >"$work/$file" &&
            git -C "$work" add -A &&
            git -C "$work" commit -qm "$msg" &&
            git -C "$work" push -q origin "$branch"
    } >"$OUT" 2>&1
    rc=$?
    rm -rf -- "$work"
    return "$rc"
}

add_local_commit() { # BRANCH FILE CONTENT [MESSAGE] (fixture failure is a test failure)
    if ! local_commit "$@"; then
        fail "fixture: could not add a local commit to '$1'"
    fi
}

# upstream_add_branch NAME BASE FILE CONTENT [MESSAGE] - add a new branch to the
# cloned upstream fixture (simulates the remote branch appearing later).
upstream_add_branch() { # NAME BASE FILE CONTENT [MESSAGE]
    local name=$1 base=$2 file=$3 content=$4 work rc
    local msg=${5:-"remote work on $name"}
    work=$(mktemp -d "$TMP/upwork.XXXXXX") || return 1
    {
        git clone -q "$UP" "$work" &&
            git -C "$work" config user.email tests@example.invalid &&
            git -C "$work" config user.name tests &&
            git -C "$work" checkout -q -b "$name" "origin/$base" &&
            mkdir -p -- "$(dirname -- "$work/$file")" &&
            printf '%s\n' "$content" >"$work/$file" &&
            git -C "$work" add -A &&
            git -C "$work" commit -qm "$msg" &&
            git -C "$work" push -q origin "$name"
    } >"$OUT" 2>&1
    rc=$?
    rm -rf -- "$work"
    return "$rc"
}

add_upstream_branch() {
    if ! upstream_add_branch "$@"; then
        fail "fixture: could not add remote branch '$1'"
    fi
}

# remote_commit BRANCH FILE CONTENT [MESSAGE] - advance an existing remote
# branch on the bare remote fixture from outside the tool (simulates a push by
# someone else).
remote_commit() { # BRANCH FILE CONTENT [MESSAGE]
    local branch=$1 file=$2 content=$3 work rc
    local msg=${4:-"remote work on $branch"}
    work=$(mktemp -d "$TMP/rwork.XXXXXX") || return 1
    {
        git clone -q -b "$branch" "$REMOTE_BARE" "$work" &&
            git -C "$work" config user.email tests@example.invalid &&
            git -C "$work" config user.name tests &&
            mkdir -p -- "$(dirname -- "$work/$file")" &&
            printf '%s\n' "$content" >"$work/$file" &&
            git -C "$work" add -A &&
            git -C "$work" commit -qm "$msg" &&
            git -C "$work" push -q origin "$branch"
    } >"$OUT" 2>&1
    rc=$?
    rm -rf -- "$work"
    return "$rc"
}

add_remote_commit() {
    if ! remote_commit "$@"; then
        fail "fixture: could not add a commit to remote branch '$1'"
    fi
}

# remote_add_branch NAME BASE FILE CONTENT [MESSAGE] - create a new remote
# branch on the bare remote fixture from BASE with one commit.
remote_add_branch() { # NAME BASE FILE CONTENT [MESSAGE]
    local name=$1 base=$2 file=$3 content=$4 work rc
    local msg=${5:-"remote work on $name"}
    work=$(mktemp -d "$TMP/radd.XXXXXX") || return 1
    {
        git clone -q "$REMOTE_BARE" "$work" &&
            git -C "$work" config user.email tests@example.invalid &&
            git -C "$work" config user.name tests &&
            git -C "$work" checkout -q -b "$name" "origin/$base" &&
            mkdir -p -- "$(dirname -- "$work/$file")" &&
            printf '%s\n' "$content" >"$work/$file" &&
            git -C "$work" add -A &&
            git -C "$work" commit -qm "$msg" &&
            git -C "$work" push -q origin "$name"
    } >"$OUT" 2>&1
    rc=$?
    rm -rf -- "$work"
    return "$rc"
}

add_remote_branch() {
    if ! remote_add_branch "$@"; then
        fail "fixture: could not add remote branch '$1'"
    fi
}

# reject_all_pushes / reject_push_ref REF / clear_push_hook - a bare-remote
# `update` hook that makes git reject a push (simulates a rejected remote write
# or a remote that moved, without any network).
reject_all_pushes() {
    printf '#!/bin/sh\nexit 1\n' >"$REMOTE_BARE/hooks/update" || return 1
    chmod +x "$REMOTE_BARE/hooks/update"
}

reject_push_ref() { # REF (short branch name -> refs/heads/REF)
    cat >"$REMOTE_BARE/hooks/update" <<EOF
#!/bin/sh
if [ "\$1" = "refs/heads/$1" ]; then
    exit 1
fi
exit 0
EOF
    chmod +x "$REMOTE_BARE/hooks/update"
}

clear_push_hook() { rm -f "$REMOTE_BARE/hooks/update"; }

# make_push_logger LOGFILE -> prints a directory containing a fake `git` that
# records every push invocation (exact argv) into LOGFILE (and its
# GIT_TERMINAL_PROMPT value into LOGFILE.env) and then runs the real git.  Used
# to prove pushes carry a no-force refspec, only the intended branch, and no
# interactive prompt.
make_push_logger() { # LOGFILE
    local log=$1 dir real
    dir="$CASE/gitbin"
    mkdir -p "$dir" || return 1
    real=$(command -v git) || return 1
    cat >"$dir/git" <<EOF
#!/usr/bin/env bash
case " \$* " in
    *" push "*)
        printf '%s\n' "\$*" >>"$log"
        printf '%s\n' "\${GIT_TERMINAL_PROMPT:-unset}" >>"${log}.env"
        ;;
esac
exec "$real" "\$@"
EOF
    chmod +x "$dir/git"
    printf '%s' "$dir"
}

# write_fake_gh BIN PR_JSON ARGS_LOG - a fake `gh` for --branch-list PR info:
# records argv into ARGS_LOG and prints PR_JSON.  FAKE_GH_FAIL=1 makes it exit
# 1 with a message, FAKE_GH_MALFORMED=1 prints non-JSON (exit 0),
# FAKE_GH_EMPTY=1 prints nothing (exit 0).  No network.
write_fake_gh() { # BIN PR_JSON ARGS_LOG
    cat >"$1" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$3"
if [ "\${FAKE_GH_FAIL:-0}" = 1 ]; then
    printf 'gh: simulated failure\n' >&2
    exit 1
fi
if [ "\${FAKE_GH_MALFORMED:-0}" = 1 ]; then
    printf 'this is not JSON\n'
    exit 0
fi
if [ "\${FAKE_GH_EMPTY:-0}" = 1 ]; then
    exit 0
fi
cat "$2"
EOF
    chmod +x "$1"
}

# expect_ancestor DESC TIP BRANCH - TIP must be reachable from BRANCH.
expect_ancestor() { # DESCRIPTION TIP BRANCH
    if git -C "$BR" merge-base --is-ancestor "$2" "refs/heads/$3" 2>/dev/null; then
        pass "$1"
    else
        fail "$1 (${2:0:12} is not an ancestor of $3)"
    fi
}

# expect_no_conflict_markers DESC - no local branch in the branch repo contains
# conflict markers.
expect_no_conflict_markers() { # DESCRIPTION
    local -a refs=()
    local rc=0
    mapfile -t refs < <(git -C "$BR" for-each-ref --format='%(refname)' refs/heads 2>/dev/null)
    if [ "${#refs[@]}" -eq 0 ]; then
        pass "$1 (no local branches)"
        return 0
    fi
    git -C "$BR" grep -n -E '^(<<<<<<<|=======$|>>>>>>>)' "${refs[@]}" >"$OUT" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then
        fail "$1 (conflict markers found in ${refs[*]})"
    else
        pass "$1"
    fi
}

# expect_no_merge_temp DESC - the tool's unique temporary merge worktree dirs
# (".m2tw-merge.XXXXXX" next to the bare branch repo) must be gone.
expect_no_merge_temp() { # DESCRIPTION
    local found
    found=$(find "$(dirname -- "$BR")" -maxdepth 1 -name '.m2tw-merge.*' -print 2>/dev/null)
    if [ -n "$found" ]; then
        fail "$1 (leftover temp merge worktree: $found)"
    else
        pass "$1"
    fi
}

# expect_merge_clean DESC - no leftover worktree / merge state after a merge.
expect_merge_clean() { # DESCRIPTION
    local n
    OUT="$TMP/out"
    : >"$OUT"
    if [ -e "${BR}.merge-worktree" ]; then
        fail "$1: no leftover legacy .merge-worktree (found ${BR}.merge-worktree)"
    else
        pass "$1: no leftover legacy .merge-worktree"
    fi
    expect_no_merge_temp "$1: no leftover .m2tw-merge.* temporary worktree dirs"
    n=$(git -C "$BR" worktree list --porcelain 2>/dev/null | grep -c '^worktree ' || true)
    expect_eq "$1: branch repo lists only its own worktree" 1 "$n"
    if [ -d "$BR/worktrees" ] && [ -n "$(ls -A "$BR/worktrees" 2>/dev/null)" ]; then
        fail "$1: no leftover entries under <branch-repo>/worktrees"
    else
        pass "$1: no leftover entries under <branch-repo>/worktrees"
    fi
    expect_no_conflict_markers "$1: no conflict markers in any local branch"
}

# --- fake pipeline ----------------------------------------------------------
# Records the exact argv of every rex-build.sh call as BEGIN / arg... / END.
PIPE="$TMP/pipeline"
PIPE_RECORD="$TMP/pipeline-record.log"
mkdir -p "$PIPE/pipeline"
: >"$PIPE_RECORD"
cat >"$PIPE/pipeline/rex-build.sh" <<EOF
#!/usr/bin/env bash
{
    printf 'BEGIN\n'
    printf '%s\n' "\$@"
    printf 'END\n'
} >>"$PIPE_RECORD"
exit 0
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$PIPE/pipeline/rex-import-source.sh"
cat >"$PIPE/pipeline/rex-install-build.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = detect ]; then
    echo '{"schema":1,"steam_libraries":[],"games":{"rex":{"candidates":[]},"m2ex":{"candidates":[]}}}'
fi
exit 0
EOF
chmod +x "$PIPE/pipeline/"*.sh

pipe_calls() { # number of rex-build.sh invocations recorded
    grep -c '^BEGIN$' "$PIPE_RECORD" 2>/dev/null || true
}

pipe_args() { # CALL_INDEX (1-based) -> one argument per line
    awk -v want="$1" '
        /^BEGIN$/ { n++; next }
        /^END$/ { next }
        n == want { print }
    ' "$PIPE_RECORD"
}

pipe_has_pair() { # CALL_INDEX FLAG VALUE
    pipe_args "$1" | awk -v f="$2" -v v="$3" '
        prev == f && $0 == v { found = 1 }
        { prev = $0 }
        END { exit !found }
    '
}

expect_pipe_pair() { # DESCRIPTION CALL FLAG VALUE
    if pipe_has_pair "$2" "$3" "$4"; then
        pass "$1"
    else
        fail "$1 (call $2 has no '$3 $4'; args: $(pipe_args "$2" | tr '\n' ' '))"
    fi
}

expect_pipe_count() { # DESCRIPTION WANTED
    expect_eq "$1" "$2" "$(pipe_calls)"
}

# --- branch-list JSON validator / accessors ---------------------------------
cat >"$TMP/bl.py" <<'PY'
import json
import re
import sys


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


DESC_FIELDS = ("name", "commit", "short", "subject", "author", "date", "note",
               "description", "description_source", "description_file")
PR_FIELDS = ("number", "title", "state", "is_draft", "url", "branch_description")


def check(path):
    data = load(path)
    if not isinstance(data, dict):
        raise AssertionError("top-level JSON must be an object")
    for key in ("repo_url", "branch_repo", "branch_repo_exists", "local", "remote",
                "remote_error", "pr_error"):
        if key not in data:
            raise AssertionError("missing key: " + key)
    for key in ("repo_url", "branch_repo", "remote_error", "pr_error"):
        if not isinstance(data[key], str):
            raise AssertionError(key + " must be a string")
    if not isinstance(data["branch_repo_exists"], bool):
        raise AssertionError("branch_repo_exists must be a boolean")
    for key in ("local", "remote"):
        if not isinstance(data[key], list):
            raise AssertionError(key + " must be a list")

    def check_entry(item, which):
        if not isinstance(item, dict):
            raise AssertionError(which + " entry must be an object")
        for key in DESC_FIELDS:
            if key not in item or not isinstance(item[key], str):
                raise AssertionError(which + " entry needs string " + key + ": " + repr(item))
        if not re.fullmatch(r"[0-9a-f]{40}", item["commit"]):
            raise AssertionError(which + " commit is not 40 hex chars: " + repr(item))
        if item["short"] != item["commit"][:8]:
            raise AssertionError(which + " short is not the first 8 chars of commit: " + repr(item))
        if not item["name"]:
            raise AssertionError(which + " name is empty: " + repr(item))
        allowed = {"note", "file", "commit"} if which == "local" else {
            "note", "pr-marker", "file", "pr-title", "commit"}
        if item["description_source"] not in allowed | {""}:
            raise AssertionError(which + " description_source is invalid: " + repr(item))
        if (item["description_source"] == "") != (item["description"] == ""):
            raise AssertionError(which + " description and description_source disagree: " + repr(item))
        if item["description_file"] not in ("", ".github/branch-description.md"):
            raise AssertionError(which + " description_file is invalid: " + repr(item["description_file"]))

    for item in data["local"]:
        check_entry(item, "local")
        if "pr" in item:
            raise AssertionError("local entry must not carry PR info: " + repr(item))
    for item in data["remote"]:
        check_entry(item, "remote")
        if "pr" not in item:
            raise AssertionError("remote entry is missing pr: " + repr(item))
        pr = item["pr"]
        if pr is not None:
            if not isinstance(pr, dict):
                raise AssertionError("remote pr must be an object or null: " + repr(pr))
            for key in PR_FIELDS:
                if key not in pr:
                    raise AssertionError("remote pr is missing " + key + ": " + repr(pr))
            if not isinstance(pr["number"], int) or isinstance(pr["number"], bool):
                raise AssertionError("remote pr.number must be an integer: " + repr(pr))
            if not isinstance(pr["is_draft"], bool):
                raise AssertionError("remote pr.is_draft must be a boolean: " + repr(pr))
            for key in ("title", "state", "url", "branch_description"):
                if not isinstance(pr[key], str):
                    raise AssertionError("remote pr." + key + " must be a string: " + repr(pr))
            extra = set(pr) - set(PR_FIELDS)
            if extra:
                raise AssertionError("remote pr has unexpected keys: " + repr(sorted(extra)))
    for key in ("local", "remote"):
        names = [item["name"] for item in data[key]]
        if names != sorted(names):
            raise AssertionError(key + " is not sorted by name: " + repr(names))
    print("OK")


def field(path, key):
    data = load(path)
    if key not in data:
        raise SystemExit("missing key: " + key)
    value = data[key]
    if isinstance(value, bool):
        print("true" if value else "false")
    else:
        print(value)


def entry(path, which, name, key):
    data = load(path)
    for item in data[which]:
        if item["name"] == name:
            value = item
            for part in key.split("."):
                if isinstance(value, dict):
                    value = value.get(part)
                else:
                    value = None
            if value is None:
                print("")
            elif isinstance(value, bool):
                print("true" if value else "false")
            else:
                print(value)
            return
    raise SystemExit("no %s entry: %s" % (which, name))


def rows(path, which):
    data = load(path)
    for item in data[which]:
        if which == "local":
            print("\t".join([item[key] for key in DESC_FIELDS]))
        else:
            pr = item.get("pr") or {}
            row = [item[key] for key in DESC_FIELDS]
            row += [str(pr.get("number", "")), str(pr.get("title", "")),
                    str(pr.get("state", "")),
                    ("true" if pr.get("is_draft") else "false") if pr else "",
                    str(pr.get("url", "")), str(pr.get("branch_description", ""))]
            print("\t".join(row))


if __name__ == "__main__":
    try:
        command = sys.argv[1]
        if command == "check":
            check(sys.argv[2])
        elif command == "field":
            field(sys.argv[2], sys.argv[3])
        elif command == "entry":
            entry(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
        elif command in ("local", "remote"):
            rows(sys.argv[2], command)
        else:
            raise SystemExit("unknown command: " + command)
    except SystemExit:
        raise
    except Exception as exc:  # noqa: BLE001 - report any parse/schema error
        print("JSON check failed: %s" % exc, file=sys.stderr)
        raise SystemExit(1)
PY

bl_get() { python3 "$TMP/bl.py" "$@"; }
bl_local() { bl_get local "$1"; }
bl_remote() { bl_get remote "$1"; }
bl_local_names() { bl_local "$1" | cut -f1; }
bl_remote_names() { bl_remote "$1" | cut -f1; }
bl_local_commit() { bl_local "$1" | awk -F'\t' -v n="$2" '$1 == n { print $2 }'; }
bl_local_short() { bl_local "$1" | awk -F'\t' -v n="$2" '$1 == n { print $3 }'; }
bl_local_subject() { bl_local "$1" | awk -F'\t' -v n="$2" '$1 == n { print $4 }'; }
bl_remote_commit() { bl_remote "$1" | awk -F'\t' -v n="$2" '$1 == n { print $2 }'; }
# bl_ent FILE local|remote NAME KEY — one field of one entry (KEY may be
# "pr.number", "pr.state", "pr.branch_description", ...; absent/null -> '').
bl_ent() { python3 "$TMP/bl.py" entry "$@"; }

expect_bl_valid() { # DESCRIPTION JSON_FILE
    local desc=$1 file=$2 msg
    if msg=$(python3 "$TMP/bl.py" check "$file" 2>&1); then
        pass "$desc"
    else
        fail "$desc ($msg)"
    fi
}

# --- case + launcher environment --------------------------------------------
# Globals set by new_case: CASE BR CL ST ART UP REPO_URL BRANCH_REPO_SET
# BRANCH_REPO_VAL BASE_BRANCH L_BRANCHES EXTRA_ENV.
new_case() { # NAME [clone-upstream]
    CASE="$TMP/$1"
    rm -rf -- "$CASE"
    mkdir -p "$CASE"
    BR="$CASE/branch-repo"
    CL="$CASE/clones"
    ST="$CASE/state"
    ART="$CASE/artifacts"
    mkdir -p "$CL" "$ST" "$ART"
    if [ "${2:-}" = clone-upstream ]; then
        UP="$CASE/upstream"
        if ! git clone -q "$BASE_UP" "$UP" >"$OUT" 2>&1; then
            fail "fixture: could not clone the upstream base for case $1"
        fi
    else
        UP="$BASE_UP"
    fi
    REPO_URL=""
    BRANCH_REPO_SET=1
    BRANCH_REPO_VAL=""
    BASE_BRANCH=""
    L_BRANCHES=""
    EXTRA_ENV=()
    OUT="$TMP/out"
    : >"$OUT"
}

# new_remote_case NAME - new_case plus a fresh bare remote cloned from the base
# upstream fixture; M2TW_REPO_URL points at that bare repo (git push works on a
# local path, so push/merge-remote tests never touch the network).
new_remote_case() { # NAME
    new_case "$1"
    REMOTE_BARE="$CASE/remote.git"
    if ! git clone -q --bare "$BASE_UP" "$REMOTE_BARE" >"$OUT" 2>&1; then
        fail "fixture: could not create the bare remote for case $1"
    fi
    REPO_URL="$REMOTE_BARE"
}

run_l() { # launcher with the isolated test environment; extra env in EXTRA_ENV
    local -a e=(
        HOME="$FAKE_HOME"
        M2TW_CONFIG_FILE=/dev/null
        M2TW_GUI_CMD="$TMP/no-such-gui"
        M2TW_GH_CMD="$GH_FAKE"
        M2TW_GH_LOGIN=no
        M2TW_INSTALL_MISSING=no
        M2TW_NOTIFY=0
        M2TW_VM_SETUP=0
        M2TW_SPACE_CHECK=0
        M2TW_MIN_FREE_GIB=0
        M2TW_STOP_VM=0
        M2TW_ARTIFACTS_ROOT="$ART"
        M2TW_PIPELINE_DIR="$PIPE"
        M2TW_CLONES_DIR="$CL"
        M2TW_STATE_DIR="$ST"
        M2TW_REPO_URL="${REPO_URL:-$UP}"
        GIT_AUTHOR_NAME=tests
        GIT_AUTHOR_EMAIL=tests@example.invalid
        GIT_COMMITTER_NAME=tests
        GIT_COMMITTER_EMAIL=tests@example.invalid
    )
    [ "${BRANCH_REPO_SET:-1}" = 1 ] && e+=(M2TW_BRANCH_REPO="${BRANCH_REPO_VAL:-$BR}")
    [ -n "${BASE_BRANCH:-}" ] && e+=(M2TW_BRANCH="$BASE_BRANCH")
    [ -n "${L_BRANCHES:-}" ] && e+=(M2TW_BRANCHES="$L_BRANCHES")
    env "${e[@]}" "${EXTRA_ENV[@]}" bash "$L" "$@"
}

# --- fixtures ---------------------------------------------------------------
FAKE_HOME="$TMP/home"
mkdir -p "$FAKE_HOME"

BASE_UP="$TMP/upstream"
mkdir -p "$BASE_UP"
(
    set -e
    cd "$BASE_UP" || exit 1
    git init -q -b 2022
    git config user.email tests@example.invalid
    git config user.name tests
    printf 'base content\n' >base.txt
    git add -A && git commit -qm 'base commit on 2022'
    git checkout -q -b beta
    printf 'beta content\n' >beta.txt
    git add -A && git commit -qm 'beta work'
    git checkout -q -b feature 2022
    printf 'feature content\n' >feature.txt
    git add -A && git commit -qm 'feature work'
    git checkout -q -b gamma 2022
    printf 'gamma content\n' >gamma.txt
    git add -A && git commit -qm 'gamma work'
    git checkout -q 2022
) >"$OUT" 2>&1
if [ -d "$BASE_UP/.git" ] && [ "$(printf 'base content\n' | git -C "$BASE_UP" show 2022:base.txt 2>/dev/null)" = "base content" ]; then
    pass 'fixture: local upstream git repo with branches 2022, beta, feature, gamma'
else
    fail 'fixture: local upstream git repo with branches 2022, beta, feature, gamma'
fi

# ===========================================================================
# 1. bash -n + --help
# ===========================================================================
printf '\n--- syntax + help ---\n'
new_case syntax-help

if bash -n "$L" >"$OUT" 2>&1; then
    pass 'bash -n launcher/m2tw-latest-build'
else
    fail 'bash -n launcher/m2tw-latest-build'
fi

expect_ok '--help exits 0' run_l --help
for token in --branch-list --create-branch --from --merge-into --merge M2TW_BRANCH_REPO --json; do
    expect_grep_fixed "--help mentions $token" "$token" "$OUT"
done
expect_grep '--help documents the create/merge local-only behaviour' 'nothing is pushed' "$OUT"
expect_grep '--help documents the atomic auto-merge behaviour' 'auto-merge only' "$OUT"
expect_grep '--help documents --ref being passed to the pipeline' '--ref' "$OUT"
# v0.0028 one-step create+merge
expect_grep_fixed '--help documents create+merge in one step' '--create-branch NAME [--from BASE] [--merge SOURCE ...]' "$OUT"
expect_grep_fixed '--help says the sources are merged in one step' 'one step' "$OUT"
expect_grep_fixed '--help says a failed merge deletes the new branch' 'new branch is deleted' "$OUT"
expect_grep_fixed '--help says a missing source means the branch is not created' 'not created' "$OUT"
expect_grep_fixed '--help says origin/NAME is not a self-merge' 'origin/NAME names the remote branch and is not a' "$OUT"
expect_grep_fixed '--help mentions self-merge' 'self-merge' "$OUT"
expect_grep_fixed '--help mentions origin/NAME sources' 'origin/NAME' "$OUT"
expect_grep_fixed 'env template documents create+merge' '--create-branch NAME [--from BASE] [--merge SOURCE ...]' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template says a merge conflict deletes the new branch' 'a merge conflict deletes the new' "$LAUNCHER_DIR/m2tw-latest-build.env"
# v0.0029 remote writes
expect_grep_fixed '--help documents create --push' '--create-branch NAME [--from BASE] [--merge SOURCE ...] [--push]' "$OUT"
expect_grep_fixed '--help documents --push-branch' '--push-branch NAME' "$OUT"
expect_grep_fixed '--help documents --merge-remote' '--merge-remote TARGET --merge SOURCE [--merge SOURCE ...]' "$OUT"
expect_grep_fixed '--help says --push then uploads the new branch' '--push then uploads the new branch to create' "$OUT"
expect_grep_fixed '--help says push-branch/merge-remote are fast-forward only and never forced' 'fast-forward only and never forced' "$OUT"
expect_grep_fixed '--help says no force-push ever' 'no force-push ever' "$OUT"
expect_grep_fixed '--help says GIT_TERMINAL_PROMPT=0' 'GIT_TERMINAL_PROMPT=0' "$OUT"
expect_grep_fixed '--help says only the named branches are pushed' 'Only the named' "$OUT"
expect_grep_fixed '--help says nothing else on the remote is changed' 'nothing else on the remote is changed' "$OUT"
expect_grep_fixed '--help says a failed --push keeps the local branch' 'if the push fails the local' "$OUT"
expect_grep_fixed '--help says --push is only valid with --create-branch' '--from and --push are only' "$OUT"
expect_grep_fixed 'env template documents --push-branch' '--push-branch NAME' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents --merge-remote' '--merge-remote TARGET --merge SOURCE ...' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents --create-branch ... --push' '--create-branch ... --push' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template says remote writes are fast-forward only' 'fast-forward' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template says remote writes never force' 'never force' "$LAUNCHER_DIR/m2tw-latest-build.env"
# v0.0030 branch descriptions, notes and PR info
expect_grep_fixed '--help documents --set-branch-description' '--set-branch-description NAME TEXT' "$OUT"
expect_grep_fixed '--help documents --set-remote-branch-description' '--set-remote-branch-description NAME TEXT' "$OUT"
expect_grep_fixed '--help documents the description file' '.github/branch-description.md' "$OUT"
expect_grep_fixed '--help documents the Branch-Description marker' 'Branch-Description:' "$OUT"
expect_grep_fixed '--help documents the local note config key' 'branch.<name>.description' "$OUT"
expect_grep_fixed '--help documents the remote note config key' 'm2tw-remote.<name>.description' "$OUT"
expect_grep_fixed '--help documents the local description precedence sources' 'description_source: note, file, commit' "$OUT"
expect_grep_fixed '--help documents the PR-title fallback source' 'pr-title' "$OUT"
expect_grep_fixed '--help documents M2TW_PR_REPO_SLUG' 'M2TW_PR_REPO_SLUG=owner/repo' "$OUT"
expect_grep_fixed '--help documents pr_error' 'pr_error' "$OUT"
expect_grep_fixed '--help documents the (no description) plain-text fallback' '(no description)' "$OUT"
expect_grep_fixed '--help says an empty TEXT clears a note' 'empty TEXT clears' "$OUT"
expect_grep_fixed 'env template documents M2TW_PR_REPO_SLUG' '#M2TW_PR_REPO_SLUG=' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents the description file' '.github/branch-description.md' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents the Branch-Description marker' 'Branch-Description:' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents the local note config key' 'branch.<name>.description' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents the remote note config key' 'm2tw-remote.<name>.description' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents --set-branch-description' '--set-branch-description NAME' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents --set-remote-branch-description' '--set-remote-branch-description NAME' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents pr_error' 'pr_error' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep_fixed 'env template documents the PR-title fallback' 'PR title -> commit subject' "$LAUNCHER_DIR/m2tw-latest-build.env"

# ===========================================================================
# 2. --branch-list
# ===========================================================================
printf '\n--- --branch-list ---\n'

# --- empty state, JSON + text, read-only -----------------------------------
new_case list-empty
JSON="$CASE/list.json"
ERR="$CASE/list.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq '--branch-list --json exits 0 in the empty state' 0 "$?"
expect_bl_valid '--branch-list --json output is valid JSON with the documented schema' "$JSON"
expect_eq 'list JSON repo_url echoes M2TW_REPO_URL' "$UP" "$(bl_get field "$JSON" repo_url)"
expect_eq 'list JSON branch_repo is the default branch-repo path' "$BR" "$(bl_get field "$JSON" branch_repo)"
expect_eq 'list JSON branch_repo_exists is false before any branch command' false "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'list JSON local is [] when the branch repo does not exist' "" "$(bl_local "$JSON")"
expect_eq 'list JSON remote_error is empty when the remote is readable' "" "$(bl_get field "$JSON" remote_error)"
expect_eq 'list JSON remote names are sorted' "$(printf '2022\nbeta\nfeature\ngamma')" "$(bl_remote_names "$JSON")"
for rb in 2022 beta feature gamma; do
    expect_eq "list JSON remote commit for $rb matches the upstream ref" "$(upstream_tip "$rb")" "$(bl_remote_commit "$JSON" "$rb")"
done
expect_no_file '--branch-list creates no branch repository' "$BR"
expect_no_file '--branch-list takes no branch-repository lock' "${BR}.lock"

expect_ok 'plain --branch-list exits 0 in the empty state' run_l --branch-list
for rb in 2022 beta feature gamma; do
    expect_grep "plain --branch-list lists remote branch $rb" "$rb" "$OUT"
done
expect_grep_fixed 'plain --branch-list names the branch repository path' "$BR" "$OUT"
expect_grep_fixed 'plain --branch-list names the source repository URL' "$UP" "$OUT"
expect_grep 'plain --branch-list shows the empty local state' '(none)' "$OUT"
expect_no_file '--branch-list (plain) creates no branch repository' "$BR"
expect_no_file '--branch-list (plain) takes no branch-repository lock' "${BR}.lock"

# --- local + remote sorted, JSON + text, read-only -------------------------
new_case list-mixed
expect_ok 'fixture: create local zeta' run_l --create-branch zeta --from 2022
expect_ok 'fixture: create local alpha from remote beta' run_l --create-branch alpha --from beta
expect_ok 'fixture: create local feat/x' run_l --create-branch feat/x --from 2022
add_local_commit zeta zeta.txt 'zeta content' 'zeta local commit'
zeta_tip=$(branch_tip zeta)
alpha_tip=$(branch_tip alpha)
featx_tip=$(branch_tip feat/x)
refs_before=$(branch_refs)
LOCK_BEFORE=0
[ -e "${BR}.lock" ] && LOCK_BEFORE=1

JSON="$CASE/list.json"
ERR="$CASE/list.err"
run_l --json --branch-list >"$JSON" 2>"$ERR"
expect_eq '--json --branch-list (either order) exits 0' 0 "$?"
expect_bl_valid 'mixed list JSON is valid and matches the schema' "$JSON"
expect_eq 'mixed list JSON repo_url' "$UP" "$(bl_get field "$JSON" repo_url)"
expect_eq 'mixed list JSON branch_repo' "$BR" "$(bl_get field "$JSON" branch_repo)"
expect_eq 'mixed list JSON branch_repo_exists is true' true "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'mixed list JSON local names are sorted' "$(printf 'alpha\nfeat/x\nzeta')" "$(bl_local_names "$JSON")"
expect_eq 'mixed list JSON remote names are sorted' "$(printf '2022\nbeta\nfeature\ngamma')" "$(bl_remote_names "$JSON")"
expect_eq 'mixed list JSON local zeta commit' "$zeta_tip" "$(bl_local_commit "$JSON" zeta)"
expect_eq 'mixed list JSON local alpha commit' "$alpha_tip" "$(bl_local_commit "$JSON" alpha)"
expect_eq 'mixed list JSON local feat/x commit' "$featx_tip" "$(bl_local_commit "$JSON" feat/x)"
expect_eq 'mixed list JSON local short is the first 8 commit chars' "${zeta_tip:0:8}" "$(bl_local_short "$JSON" zeta)"
expect_eq 'mixed list JSON local subject is the branch tip subject' 'zeta local commit' "$(bl_local_subject "$JSON" zeta)"
expect_eq 'mixed list JSON local alpha is based on beta work' 'beta work' "$(bl_local_subject "$JSON" alpha)"
expect_eq 'mixed list JSON local feat/x subject' 'base commit on 2022' "$(bl_local_subject "$JSON" feat/x)"
expect_eq 'mixed list JSON remote_error is empty' "" "$(bl_get field "$JSON" remote_error)"
for rb in 2022 beta feature gamma; do
    expect_eq "mixed list JSON remote commit for $rb matches the upstream ref" "$(upstream_tip "$rb")" "$(bl_remote_commit "$JSON" "$rb")"
done
expect_eq '--branch-list --json does not modify branch-repo refs' "$refs_before" "$(branch_refs)"
LOCK_AFTER=0
[ -e "${BR}.lock" ] && LOCK_AFTER=1
expect_eq '--branch-list --json creates no branch-repository lock' "$LOCK_BEFORE" "$LOCK_AFTER"
expect_eq '--branch-list --json leaves the state dir untouched' "" "$(ls -A "$ST" 2>/dev/null)"
expect_eq '--branch-list --json leaves the clones dir untouched' "" "$(ls -A "$CL" 2>/dev/null)"

expect_ok 'plain --branch-list exits 0 with local + remote branches' run_l --branch-list
for name in alpha feat/x zeta 2022 beta feature gamma; do
    expect_grep "plain --branch-list includes $name" "$name" "$OUT"
done
expect_grep_fixed 'plain --branch-list includes the local branch repo path' "$BR" "$OUT"
if grep -qF -e 'alpha' -e 'zeta' "$OUT" && grep -qF 'zeta local commit' "$OUT"; then
    pass 'plain --branch-list shows local branch subjects'
else
    fail 'plain --branch-list shows local branch subjects'
fi
expect_eq 'plain --branch-list does not modify branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'plain --branch-list leaves the state dir untouched' "" "$(ls -A "$ST" 2>/dev/null)"
expect_eq 'plain --branch-list leaves the clones dir untouched' "" "$(ls -A "$CL" 2>/dev/null)"

# --- remote error handling --------------------------------------------------
new_case list-remote-error
MISSING_REMOTE="$CASE/does-not-exist"
REPO_URL="$MISSING_REMOTE"
JSON="$CASE/remote-error.json"
ERR="$CASE/remote-error.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq '--branch-list --json exits 0 when the remote is unreachable' 0 "$?"
expect_bl_valid 'remote-error list JSON is valid and matches the schema' "$JSON"
expect_eq 'remote-error list JSON repo_url is the requested URL' "$MISSING_REMOTE" "$(bl_get field "$JSON" repo_url)"
expect_eq 'remote-error list JSON branch_repo_exists is false' false "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'remote-error list JSON local is []' "" "$(bl_local "$JSON")"
expect_eq 'remote-error list JSON remote is []' "" "$(bl_remote "$JSON")"
if [ -n "$(bl_get field "$JSON" remote_error)" ]; then
    pass 'remote-error list JSON has a non-empty remote_error'
else
    fail 'remote-error list JSON has a non-empty remote_error'
fi
expect_no_file 'remote-error --branch-list creates no branch repository' "$BR"
expect_eq 'remote-error --branch-list leaves the state dir untouched' "" "$(ls -A "$ST" 2>/dev/null)"

# plain text mode warns on stderr and marks the remote list unavailable
run_l --branch-list >"$OUT" 2>"$CASE/remote-error-text.err"
expect_eq 'plain --branch-list exits 0 when the remote is unreachable' 0 "$?"
expect_grep_i 'plain remote-error list prints a warning on stderr' 'warning' "$CASE/remote-error-text.err"
expect_grep 'plain remote-error list marks the remote unavailable' 'unavailable' "$OUT"
expect_grep 'plain remote-error list shows the empty local state' '(none)' "$OUT"
expect_no_file 'plain remote-error --branch-list creates no branch repository' "$BR"

# A non-git path as the repo URL is also an unreadable remote.
printf 'this is not a git repository\n' >"$CASE/not-a-repo"
REPO_URL="$CASE/not-a-repo"
JSON="$CASE/invalid-url.json"
ERR="$CASE/invalid-url.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq '--branch-list --json exits 0 for a non-git repo URL' 0 "$?"
expect_bl_valid 'non-git-URL list JSON is valid and matches the schema' "$JSON"
expect_eq 'non-git-URL list JSON remote is []' "" "$(bl_remote "$JSON")"
if [ -n "$(bl_get field "$JSON" remote_error)" ]; then
    pass 'non-git-URL list JSON has a non-empty remote_error'
else
    fail 'non-git-URL list JSON has a non-empty remote_error'
fi

# Local branches are still listed when the remote is unreachable.
REPO_URL=""
expect_ok 'fixture: create local loc before the remote goes away' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'local content' 'loc local commit'
loc_tip=$(branch_tip loc)
refs_before=$(branch_refs)
REPO_URL="$MISSING_REMOTE"
JSON="$CASE/with-local.json"
ERR="$CASE/with-local.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq '--branch-list --json exits 0 with local branches + unreachable remote' 0 "$?"
expect_bl_valid 'local + remote-error list JSON is valid and matches the schema' "$JSON"
expect_eq 'remote-error list JSON branch_repo_exists is true with local branches' true "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'remote-error list still lists local branches' 'loc' "$(bl_local_names "$JSON")"
expect_eq 'remote-error list local commit' "$loc_tip" "$(bl_local_commit "$JSON" loc)"
expect_eq 'remote-error list JSON remote is []' "" "$(bl_remote "$JSON")"
if [ -n "$(bl_get field "$JSON" remote_error)" ]; then
    pass 'remote-error list JSON remote_error is non-empty with local branches'
else
    fail 'remote-error list JSON remote_error is non-empty with local branches'
fi
expect_eq 'remote-error list does not modify branch-repo refs' "$refs_before" "$(branch_refs)"

REPO_URL="$MISSING_REMOTE"
run_l --branch-list >"$OUT" 2>"$CASE/with-local-text.err"
expect_eq 'plain --branch-list exits 0 with local branches + unreachable remote' 0 "$?"
expect_grep 'plain --branch-list still lists local loc with unreachable remote' 'loc' "$OUT"
expect_grep 'plain --branch-list marks the remote unavailable' 'unavailable' "$OUT"
expect_grep_i 'plain --branch-list warns about the remote failure' 'warning' "$CASE/with-local-text.err"

# --- --json validation ------------------------------------------------------
new_case json-validation
expect_rc '--json without a JSON-capable mode is rejected' 2 run_l --json
expect_grep_fixed '--json rejection names --branch-list' '--branch-list' "$OUT"
expect_grep '--json rejection names the other allowed modes' 'space-plan' "$OUT"
expect_no_file 'rejected --json creates no branch repository' "$BR"

expect_rc '--json with --create-branch is rejected' 2 run_l --json --create-branch jv --from 2022
expect_no_file 'rejected --json --create-branch creates no branch repository' "$BR"

expect_rc '--json with --merge-into is rejected' 2 run_l --json --merge-into t --merge 2022
expect_no_file 'rejected --json --merge-into creates no branch repository' "$BR"

# ===========================================================================
# 3. --create-branch
# ===========================================================================
printf '\n--- --create-branch ---\n'

new_case create-basic
up_before=$(upstream_refs)

# default base = M2TW_BRANCH (launcher default 2022)
run_l --create-branch def2022 >"$OUT" 2>&1
expect_eq '--create-branch with the default base exits 0' 0 "$?"
def2022_tip=$(branch_tip def2022)
expect_eq 'default base (2022) creates the branch at the remote 2022 tip' "$(upstream_tip 2022)" "$def2022_tip"
expect_grep 'create output names the new branch' 'def2022' "$OUT"
expect_grep 'create output names the base branch' '2022' "$OUT"
expect_grep 'create output shows the base kind (remote)' 'base: remote' "$OUT"
expect_grep 'create output shows the tip commit' "${def2022_tip:0:8}" "$OUT"
expect_grep 'create output says the branch is local-only' 'local' "$OUT"
expect_eq 'create made the branch repo a bare repository' true "$(git -C "$BR" rev-parse --is-bare-repository 2>/dev/null)"
expect_eq 'branch repo origin points at M2TW_REPO_URL' "$UP" "$(git -C "$BR" remote get-url origin 2>/dev/null)"
expect_eq 'create fetched the remote base into refs/remotes/origin/2022' "$(upstream_tip 2022)" "$(git -C "$BR" rev-parse --verify --quiet 'refs/remotes/origin/2022^{commit}' 2>/dev/null || true)"

# no upstream tracking, so a later git push cannot target a remote branch
expect_eq 'created branch has no branch.<name>.remote tracking config' "" "$(git -C "$BR" config --get branch.def2022.remote 2>/dev/null || true)"
expect_eq 'created branch has no branch.<name>.merge tracking config' "" "$(git -C "$BR" config --get branch.def2022.merge 2>/dev/null || true)"
if git -C "$BR" rev-parse --abbrev-ref 'def2022@{upstream}' >/dev/null 2>&1; then
    fail 'created branch has no upstream (def2022@{upstream} resolved)'
else
    pass 'created branch has no upstream (def2022@{upstream} does not resolve)'
fi
expect_eq 'origin refs are unchanged by --create-branch' "$up_before" "$(upstream_refs)"

# explicit remote base
expect_ok '--create-branch --from gamma (remote base) exits 0' run_l --create-branch from-gamma --from gamma
expect_eq '--from gamma creates the branch at the remote gamma tip' "$(upstream_tip gamma)" "$(branch_tip from-gamma)"
expect_grep 'remote base output names gamma as the base' 'base: remote gamma' "$OUT"
expect_eq 'explicit remote base fetched refs/remotes/origin/gamma' "$(upstream_tip gamma)" "$(git -C "$BR" rev-parse --verify --quiet 'refs/remotes/origin/gamma^{commit}' 2>/dev/null || true)"
expect_eq 'explicit origin/NAME base has no tracking config' "" "$(git -C "$BR" config --get branch.from-gamma.remote 2>/dev/null || true)"

# explicit origin/beta (forces remote; no local beta exists here)
expect_ok '--create-branch --from origin/beta exits 0' run_l --create-branch from-origin-beta --from origin/beta
expect_eq '--from origin/beta creates the branch at the remote beta tip' "$(upstream_tip beta)" "$(branch_tip from-origin-beta)"
expect_grep 'origin/beta base output names remote beta' 'base: remote beta' "$OUT"

# default base honours M2TW_BRANCH (a non-2022 remote branch)
BASE_BRANCH=beta
run_l --create-branch from-envbase >"$OUT" 2>&1
expect_eq '--create-branch with M2TW_BRANCH=beta exits 0' 0 "$?"
expect_eq 'default base follows M2TW_BRANCH (beta)' "$(upstream_tip beta)" "$(branch_tip from-envbase)"
expect_grep 'M2TW_BRANCH base output names beta' 'base: remote beta' "$OUT"
BASE_BRANCH=""

# local base
expect_ok 'fixture: create localbase from remote 2022' run_l --create-branch localbase --from 2022
add_local_commit localbase local.txt 'local base content' 'local base commit'
localbase_tip=$(branch_tip localbase)
expect_ok '--create-branch --from <local branch> exits 0' run_l --create-branch child --from localbase
expect_eq 'local base creates the branch at the local (not remote) tip' "$localbase_tip" "$(branch_tip child)"
expect_grep 'local base output names localbase as the base' 'base: local localbase' "$OUT"
expect_grep 'local base output shows the local tip' "${localbase_tip:0:8}" "$OUT"
expect_eq 'local-based child inherits the local content' 'local base content' "$(git -C "$BR" show child:local.txt 2>/dev/null)"
expect_eq 'local-based child has no tracking config' "" "$(git -C "$BR" config --get branch.child.remote 2>/dev/null || true)"

# default base that resolves to a local branch (M2TW_BRANCH=localbase)
BASE_BRANCH=localbase
run_l --create-branch child-default-local >"$OUT" 2>&1
expect_eq '--create-branch with M2TW_BRANCH=<local> exits 0' 0 "$?"
expect_eq 'default base resolves a local branch first' "$localbase_tip" "$(branch_tip child-default-local)"
expect_grep 'default local base output says local' 'base: local localbase' "$OUT"
BASE_BRANCH=""

# origin/NAME forces the remote branch even when a local branch has that name
expect_rc '--from origin/localbase fails when the remote has no localbase' 4 run_l --create-branch from-origin-local --from origin/localbase
if git -C "$BR" show-ref --verify refs/heads/from-origin-local >/dev/null 2>&1; then
    fail 'missing remote base (origin/localbase) created no branch'
else
    pass 'missing remote base (origin/localbase) created no branch'
fi

# duplicate local name
refs_before=$(branch_refs)
expect_rc 'duplicate local branch name is refused' 2 run_l --create-branch def2022 --from 2022
expect_grep 'duplicate local refusal explains that it already exists' 'already exists' "$OUT"
expect_eq 'duplicate local refusal leaves the existing tip unchanged' "$def2022_tip" "$(branch_tip def2022)"
expect_eq 'duplicate local refusal changes no refs' "$refs_before" "$(branch_refs)"

# duplicate remote name (no local branch of that name)
expect_rc 'duplicate remote branch name is refused' 2 run_l --create-branch beta --from 2022
expect_grep 'duplicate remote refusal explains that it exists remotely' 'remote' "$OUT"
if git -C "$BR" show-ref --verify refs/heads/beta >/dev/null 2>&1; then
    fail 'duplicate remote refusal created no local beta branch'
else
    pass 'duplicate remote refusal created no local beta branch'
fi

# invalid names (all rejected by `git check-ref-format --branch`)
for bad in 'bad..name' 'bad name' '-bad' 'bad~name' 'bad.lock' '.bad' 'bad/'; do
    expect_rc "invalid branch name '$bad' is refused" 2 run_l --create-branch "$bad" --from 2022
done
expect_rc 'invalid base branch name is refused' 2 run_l --create-branch invalid-base --from 'bad..base'
expect_rc '--create-branch without a name is refused' 2 run_l --create-branch
expect_rc '--create-branch without --from value is refused' 2 run_l --create-branch missing-from --from

# missing base (remote reachable)
refs_before=$(branch_refs)
expect_rc 'missing base branch is refused with exit 4' 4 run_l --create-branch nobase --from no-such-base
expect_grep 'missing base reports that the branch was not found' 'not found' "$OUT"
if git -C "$BR" show-ref --verify refs/heads/nobase >/dev/null 2>&1; then
    fail 'missing base created no branch'
else
    pass 'missing base created no branch'
fi
expect_rc 'missing explicit origin/ base is refused with exit 4' 4 run_l --create-branch nobase2 --from origin/no-such-remote
if git -C "$BR" show-ref --verify refs/heads/nobase2 >/dev/null 2>&1; then
    fail 'missing origin/ base created no branch'
else
    pass 'missing origin/ base created no branch'
fi
expect_eq 'failed create attempts do not change branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'origin refs are still unchanged after all create tests' "$up_before" "$(upstream_refs)"

# --- local-vs-remote precedence for --from (clone of upstream) --------------
new_case create-precedence clone-upstream
expect_ok 'fixture: create local topic from remote 2022' run_l --create-branch topic --from 2022
add_local_commit topic topic-local.txt 'local topic content' 'local topic commit'
local_topic=$(branch_tip topic)
add_upstream_branch topic 2022 topic-remote.txt 'remote topic content' 'remote topic commit'
remote_topic=$(upstream_tip topic)
if [ "$local_topic" != "$remote_topic" ] && [ -n "$local_topic" ] && [ -n "$remote_topic" ]; then
    pass 'fixture: local topic and remote topic have different tips'
else
    fail 'fixture: local topic and remote topic have different tips'
fi
up_after_add=$(upstream_refs)

expect_ok '--from topic resolves the local branch first' run_l --create-branch child-local --from topic
expect_eq 'local base wins over the same-named remote branch' "$local_topic" "$(branch_tip child-local)"
expect_grep 'local-wins base output says local' 'base: local topic' "$OUT"
expect_eq 'local-wins child gets the local content' 'local topic content' "$(git -C "$BR" show child-local:topic-local.txt 2>/dev/null)"

expect_ok '--from origin/topic resolves the remote branch' run_l --create-branch child-origin --from origin/topic
expect_eq 'origin/topic base forces the remote tip' "$remote_topic" "$(branch_tip child-origin)"
expect_grep 'origin/ base output says remote' 'base: remote topic' "$OUT"
expect_eq 'origin/ child gets the remote content' 'remote topic content' "$(git -C "$BR" show child-origin:topic-remote.txt 2>/dev/null)"
expect_eq 'create from a local/remote base never writes to origin' "$up_after_add" "$(upstream_refs)"

# --- remote unreachable during create (best-effort duplicate check) ---------
new_case create-offline
expect_ok 'fixture: create base for the offline create test' run_l --create-branch base --from 2022
add_local_commit base base-local.txt 'base local content' 'base local commit'
base_tip=$(branch_tip base)
up_before=$(upstream_refs)
MISSING_REMOTE="$CASE/no-such-remote"
REPO_URL="$MISSING_REMOTE"

run_l --create-branch offline --from base >"$OUT" 2>&1
expect_eq 'create from a local base succeeds when the remote is unreachable' 0 "$?"
expect_grep_i 'unreachable remote duplicate check only warns' 'warning' "$OUT"
expect_grep_i 'offline create output mentions the remote check' 'remote' "$OUT"
expect_eq 'offline-created branch has the local base tip' "$base_tip" "$(branch_tip offline)"
expect_eq 'offline create does not write to origin' "$up_before" "$(upstream_refs)"

expect_rc 'create from an unavailable remote base still fails with exit 4' 4 run_l --create-branch offremote --from 2022
if git -C "$BR" show-ref --verify refs/heads/offremote >/dev/null 2>&1; then
    fail 'unavailable remote base created no branch'
else
    pass 'unavailable remote base created no branch'
fi
expect_rc 'create from origin/NAME with an unreachable remote fails with exit 4' 4 run_l --create-branch offremote2 --from origin/2022
expect_eq 'offline create failures do not write to origin' "$up_before" "$(upstream_refs)"

# --- M2TW_BRANCH_REPO default + custom paths --------------------------------
new_case default-repo
BRANCH_REPO_SET=0
DEFAULT_BR="$CL/branch-repo"
JSON="$CASE/default-list.json"
ERR="$CASE/default-list.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq 'default branch-repo list exits 0' 0 "$?"
expect_bl_valid 'default branch-repo list JSON is valid' "$JSON"
expect_eq 'default branch_repo is $M2TW_CLONES_DIR/branch-repo' "$DEFAULT_BR" "$(bl_get field "$JSON" branch_repo)"
expect_eq 'default branch_repo_exists is false before creation' false "$(bl_get field "$JSON" branch_repo_exists)"
expect_no_file 'default --branch-list creates no branch repository' "$DEFAULT_BR"
expect_eq 'default --branch-list leaves the clones dir untouched' "" "$(ls -A "$CL" 2>/dev/null)"

expect_ok '--create-branch with the default branch-repo path exits 0' run_l --create-branch def --from 2022
expect_dir 'default branch repository is created under M2TW_CLONES_DIR' "$DEFAULT_BR"
expect_eq 'default branch repository is bare' true "$(git -C "$DEFAULT_BR" rev-parse --is-bare-repository 2>/dev/null)"
expect_eq 'default branch repository holds the new branch at the remote tip' "$(upstream_tip 2022)" "$(git -C "$DEFAULT_BR" rev-parse --verify --quiet 'refs/heads/def^{commit}' 2>/dev/null || true)"
expect_no_file 'default branch repo does not use the case branch-repo override path' "$BR"

JSON="$CASE/default-list2.json"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq 'default branch-repo list (after create) exits 0' 0 "$?"
expect_bl_valid 'default branch-repo list JSON (after create) is valid' "$JSON"
expect_eq 'default branch_repo_exists is true after creation' true "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'default list includes the created local branch' 'def' "$(bl_local_names "$JSON")"

new_case custom-repo
BR="$CASE/custom/deeper/br-repo"
JSON="$CASE/custom-list.json"
ERR="$CASE/custom-list.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq 'custom branch-repo list exits 0 before creation' 0 "$?"
expect_bl_valid 'custom branch-repo list JSON is valid' "$JSON"
expect_eq 'custom branch_repo is reported verbatim' "$BR" "$(bl_get field "$JSON" branch_repo)"
expect_eq 'custom branch_repo_exists is false before creation' false "$(bl_get field "$JSON" branch_repo_exists)"
expect_no_file 'custom --branch-list creates no branch repository' "$BR"

expect_ok '--create-branch writes to the custom M2TW_BRANCH_REPO' run_l --create-branch cust --from 2022
expect_dir 'custom branch repository is created at M2TW_BRANCH_REPO' "$BR"
expect_eq 'custom branch repository is bare' true "$(git -C "$BR" rev-parse --is-bare-repository 2>/dev/null)"
expect_eq 'custom branch repo holds cust at the remote 2022 tip' "$(upstream_tip 2022)" "$(branch_tip cust)"
expect_no_file 'custom M2TW_BRANCH_REPO does not create the default branch-repo path' "$CL/branch-repo"

# create + merge work in the custom repo, still with no temp worktree leftover
expect_ok 'fixture: custom create s1' run_l --create-branch s1 --from 2022
expect_ok 'fixture: custom create target' run_l --create-branch target --from 2022
add_local_commit s1 s1.txt 'custom s1 content'
run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'merge in the custom branch repository exits 0' 0 "$?"
expect_eq 'custom merge brings in the source content' 'custom s1 content' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"
expect_no_file 'custom merge leaves no legacy .merge-worktree beside the custom repo' "${BR}.merge-worktree"
expect_no_merge_temp 'custom merge leaves no .m2tw-merge.* temp worktree dirs beside the custom repo'
expect_no_file 'custom merge still does not create the default branch-repo path' "$CL/branch-repo"

JSON="$CASE/custom-list2.json"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq 'custom branch-repo list (after create + merge) exits 0' 0 "$?"
expect_bl_valid 'custom branch-repo list JSON (after create + merge) is valid' "$JSON"
expect_eq 'custom branch_repo_exists is true after creation' true "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'custom list local names are sorted' "$(printf 'cust\ns1\ntarget')" "$(bl_local_names "$JSON")"

# ===========================================================================
# 4. --merge-into / --merge
# ===========================================================================
printf '\n--- --merge-into / --merge ---\n'

# --- clean multi-source merge, then further merges --------------------------
new_case merge-multi
expect_ok 'fixture: create target' run_l --create-branch target --from 2022
expect_ok 'fixture: create s1' run_l --create-branch s1 --from 2022
expect_ok 'fixture: create s2' run_l --create-branch s2 --from 2022
expect_ok 'fixture: create other' run_l --create-branch other --from 2022
# give the target its own commit so both source merges are real merge commits
add_local_commit target target.txt 'target content' 'target commit'
add_local_commit s1 s1.txt 'from s1'
add_local_commit s2 s2.txt 'from s2'
add_local_commit other other.txt 'from other'
s1_tip=$(branch_tip s1)
s2_tip=$(branch_tip s2)
orig_tip=$(branch_tip target)
up_before=$(upstream_refs)

run_l --merge-into target --merge s1 --merge s2 >"$OUT" 2>&1
expect_eq 'clean multi-source merge exits 0' 0 "$?"
new_tip=$(branch_tip target)
if [ "$new_tip" != "$orig_tip" ] && [ -n "$new_tip" ]; then
    pass 'clean multi-source merge advanced the target tip'
else
    fail 'clean multi-source merge advanced the target tip'
fi
expect_eq 'target contains content from s1' 'from s1' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"
expect_eq 'target contains content from s2' 'from s2' "$(git -C "$BR" show target:s2.txt 2>/dev/null)"
expect_eq 'target still contains the base content' 'base content' "$(git -C "$BR" show target:base.txt 2>/dev/null)"
expect_eq 'target keeps its own content' 'target content' "$(git -C "$BR" show target:target.txt 2>/dev/null)"
expect_ancestor 's1 tip is an ancestor of target' "$s1_tip" target
expect_ancestor 's2 tip is an ancestor of target' "$s2_tip" target
git -C "$BR" log --format='%s' target >"$CASE/target-log.txt" 2>/dev/null
expect_grep "merge commit message names s1 and the target" "Merge branch 's1' into target" "$CASE/target-log.txt"
expect_grep "merge commit message names s2 and the target" "Merge branch 's2' into target" "$CASE/target-log.txt"
expect_grep 'merge output lists the merged sources' 'merged: s1 s2' "$OUT"
expect_grep 'merge output reports the new target tip' "new tip: ${new_tip:0:12}" "$OUT"
expect_grep 'merge output says the branch is local-only' 'local only' "$OUT"
expect_merge_clean 'clean multi-source merge'
expect_eq 'multi-source merge does not write to origin' "$up_before" "$(upstream_refs)"
expect_eq 'multi-source merge leaves other local branches unchanged' "$(branch_tip other)" "$(git -C "$BR" rev-parse --verify --quiet 'refs/heads/other^{commit}' 2>/dev/null || true)"

# merging the same source again is an "already up to date" success
before_tip=$(branch_tip target)
run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'already-up-to-date merge exits 0' 0 "$?"
expect_eq 'already-up-to-date merge leaves the target tip unchanged' "$before_tip" "$(branch_tip target)"
expect_grep 'already-up-to-date output says so' 'already up to date' "$OUT"
expect_merge_clean 'already-up-to-date merge'
expect_eq 'already-up-to-date merge does not write to origin' "$up_before" "$(upstream_refs)"

# a merged branch can be merged further (and can itself be a merge source)
expect_ok 'fixture: create s3' run_l --create-branch s3 --from 2022
add_local_commit s3 s3.txt 'from s3'
before_tip=$(branch_tip target)
run_l --merge-into target --merge s3 >"$OUT" 2>&1
expect_eq 'merging another source into an already-merged target exits 0' 0 "$?"
if [ "$(branch_tip target)" != "$before_tip" ]; then
    pass 'further merge advanced the target tip again'
else
    fail 'further merge advanced the target tip again'
fi
expect_eq 'further merge brings in the s3 content' 'from s3' "$(git -C "$BR" show target:s3.txt 2>/dev/null)"
expect_eq 'further merge keeps the earlier merge content' 'from s1' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"

run_l --merge-into other --merge target >"$OUT" 2>&1
expect_eq 'a merged local branch can be used as a merge source' 0 "$?"
expect_eq 'the second target gets s1 content through the merged branch' 'from s1' "$(git -C "$BR" show other:s1.txt 2>/dev/null)"
expect_eq 'the second target gets s2 content through the merged branch' 'from s2' "$(git -C "$BR" show other:s2.txt 2>/dev/null)"
expect_eq 'the second target gets s3 content through the merged branch' 'from s3' "$(git -C "$BR" show other:s3.txt 2>/dev/null)"
expect_eq 'the second target keeps its own content' 'from other' "$(git -C "$BR" show other:other.txt 2>/dev/null)"
expect_merge_clean 'merge of a merged branch as source'
expect_eq 'chained merges do not write to origin' "$up_before" "$(upstream_refs)"

# --- fast-forward allowed ----------------------------------------------------
new_case merge-ff
expect_ok 'fixture: create ff target' run_l --create-branch target --from 2022
expect_ok 'fixture: create ff source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'ff content'
s1_tip=$(branch_tip s1)
orig_tip=$(branch_tip target)
up_before=$(upstream_refs)
run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'fast-forward merge exits 0' 0 "$?"
expect_eq 'fast-forward merge moves the target to the source tip' "$s1_tip" "$(branch_tip target)"
expect_eq 'fast-forward merge records no merge commit' 0 "$(git -C "$BR" rev-list --merges --count target 2>/dev/null || echo 0)"
expect_eq 'fast-forward merge brings in the source content' 'ff content' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"
if [ "$(branch_tip target)" != "$orig_tip" ]; then
    pass 'fast-forward merge advanced the target tip'
else
    fail 'fast-forward merge advanced the target tip'
fi
expect_merge_clean 'fast-forward merge'
expect_eq 'fast-forward merge does not write to origin' "$up_before" "$(upstream_refs)"

# --- remote sources (local first, origin/ forces remote, fetched on demand) --
new_case merge-remote
expect_ok 'fixture: create remote-merge target' run_l --create-branch target --from 2022
up_before=$(upstream_refs)
run_l --merge-into target --merge gamma >"$OUT" 2>&1
expect_eq 'merging a remote-only source by name exits 0' 0 "$?"
expect_eq 'remote source merge fast-forwards the target to the remote gamma tip' "$(upstream_tip gamma)" "$(branch_tip target)"
expect_eq 'remote source merge brings in gamma content' 'gamma content' "$(git -C "$BR" show target:gamma.txt 2>/dev/null)"
expect_eq 'remote source merge fetched refs/remotes/origin/gamma' "$(upstream_tip gamma)" "$(git -C "$BR" rev-parse --verify --quiet 'refs/remotes/origin/gamma^{commit}' 2>/dev/null || true)"
expect_merge_clean 'remote source merge'
expect_eq 'remote source merge does not write to origin' "$up_before" "$(upstream_refs)"

expect_ok 'fixture: create origin/ target' run_l --create-branch target2 --from 2022
run_l --merge-into target2 --merge origin/beta >"$OUT" 2>&1
expect_eq 'merging an explicit origin/NAME source exits 0' 0 "$?"
expect_eq 'origin/beta merge fast-forwards the target to the remote beta tip' "$(upstream_tip beta)" "$(branch_tip target2)"
expect_eq 'origin/beta merge brings in beta content' 'beta content' "$(git -C "$BR" show target2:beta.txt 2>/dev/null)"
expect_merge_clean 'explicit origin/NAME source merge'
expect_eq 'explicit origin/NAME merge does not write to origin' "$up_before" "$(upstream_refs)"

# --- --merge origin/TARGET is allowed: merges remote TARGET into local TARGET -
new_case merge-origin-target clone-upstream
expect_ok 'fixture: create local foo' run_l --create-branch foo --from 2022
add_local_commit foo local-foo.txt 'local foo content' 'local foo commit'
local_foo_tip=$(branch_tip foo)
add_upstream_branch foo 2022 remote-foo.txt 'remote foo content' 'remote foo commit'
remote_foo_tip=$(upstream_tip foo)
up_before=$(upstream_refs)
if [ -n "$local_foo_tip" ] && [ -n "$remote_foo_tip" ] && [ "$local_foo_tip" != "$remote_foo_tip" ]; then
    pass 'fixture: local foo and remote foo have diverged'
else
    fail 'fixture: local foo and remote foo have diverged'
fi

run_l --merge-into foo --merge origin/foo >"$OUT" 2>&1
expect_eq 'merging origin/TARGET into local TARGET is allowed (exit 0)' 0 "$?"
expect_eq 'origin/TARGET merge keeps the local target content' 'local foo content' "$(git -C "$BR" show foo:local-foo.txt 2>/dev/null)"
expect_eq 'origin/TARGET merge brings in the remote target content' 'remote foo content' "$(git -C "$BR" show foo:remote-foo.txt 2>/dev/null)"
expect_ancestor 'local pre-merge target tip is an ancestor of the merged target' "$local_foo_tip" foo
expect_ancestor 'remote target tip is an ancestor of the merged target' "$remote_foo_tip" foo
if [ "$(branch_tip foo)" != "$remote_foo_tip" ] && [ "$(branch_tip foo)" != "$local_foo_tip" ]; then
    pass 'origin/TARGET merge creates a merge commit when local and remote TARGET diverged'
else
    fail 'origin/TARGET merge creates a merge commit when local and remote TARGET diverged'
fi
expect_grep_fixed 'origin/TARGET merge output reports the merge' "source 'foo': merged" "$OUT"
expect_merge_clean 'origin/TARGET merge'
expect_eq 'origin/TARGET merge does not write to origin' "$up_before" "$(upstream_refs)"
expect_eq 'origin/TARGET merge leaves the remote target at its own tip' "$remote_foo_tip" "$(upstream_tip foo)"

# plain --merge TARGET (the local branch into itself) is still refused
foo_tip_before=$(branch_tip foo)
expect_rc 'plain --merge TARGET (local self-merge) is still refused' 2 run_l --merge-into foo --merge foo
expect_grep 'plain self-merge refusal says it is a self merge' 'itself' "$OUT"
expect_eq 'plain self-merge refusal leaves the target tip unchanged' "$foo_tip_before" "$(branch_tip foo)"
expect_merge_clean 'plain self-merge refusal'
expect_eq 'plain self-merge refusal does not write to origin' "$up_before" "$(upstream_refs)"

# fast-forward of origin/TARGET is allowed too
expect_ok 'fixture: create local baz' run_l --create-branch baz --from 2022
add_upstream_branch baz 2022 remote-baz.txt 'remote baz content' 'remote baz commit'
remote_baz_tip=$(upstream_tip baz)
up_before2=$(upstream_refs)
run_l --merge-into baz --merge origin/baz >"$OUT" 2>&1
expect_eq 'origin/TARGET merge fast-forwards when local TARGET has no local commits' 0 "$?"
expect_eq 'origin/TARGET fast-forward moves the local target to the remote tip' "$remote_baz_tip" "$(branch_tip baz)"
expect_eq 'origin/TARGET fast-forward brings in the remote content' 'remote baz content' "$(git -C "$BR" show baz:remote-baz.txt 2>/dev/null)"
expect_merge_clean 'origin/TARGET fast-forward merge'
expect_eq 'origin/TARGET fast-forward merge does not write to origin' "$up_before2" "$(upstream_refs)"
expect_eq 'origin/TARGET fast-forward leaves the remote target at its own tip' "$remote_baz_tip" "$(upstream_tip baz)"

# --- local-vs-remote precedence and origin/ forcing for merge sources -------
new_case merge-precedence clone-upstream
expect_ok 'fixture: create local topic for the merge precedence test' run_l --create-branch topic --from 2022
add_local_commit topic topic-local.txt 'local topic content' 'local topic commit'
local_topic=$(branch_tip topic)
add_upstream_branch topic 2022 topic-remote.txt 'remote topic content' 'remote topic commit'
remote_topic=$(upstream_tip topic)
up_before=$(upstream_refs)
expect_ok 'fixture: create merge-precedence target' run_l --create-branch target --from 2022
expect_ok 'fixture: create merge-precedence target2' run_l --create-branch target2 --from 2022

run_l --merge-into target --merge topic >"$OUT" 2>&1
expect_eq 'merge --merge topic resolves the local branch first' 0 "$?"
expect_eq 'local-first merge source uses the local tip' "$local_topic" "$(branch_tip target)"
expect_eq 'local-first merge source brings in local content' 'local topic content' "$(git -C "$BR" show target:topic-local.txt 2>/dev/null)"
if git -C "$BR" cat-file -e target:topic-remote.txt 2>/dev/null; then
    fail 'local-first merge source did not merge the remote topic content'
else
    pass 'local-first merge source did not merge the remote topic content'
fi

run_l --merge-into target2 --merge origin/topic >"$OUT" 2>&1
expect_eq 'merge --merge origin/topic forces the remote source' 0 "$?"
expect_eq 'origin/ merge source uses the remote tip' "$remote_topic" "$(branch_tip target2)"
expect_eq 'origin/ merge source brings in remote content' 'remote topic content' "$(git -C "$BR" show target2:topic-remote.txt 2>/dev/null)"
if git -C "$BR" cat-file -e target2:topic-local.txt 2>/dev/null; then
    fail 'origin/ merge source did not merge the local topic content'
else
    pass 'origin/ merge source did not merge the local topic content'
fi
expect_merge_clean 'merge source precedence'
expect_eq 'merge source precedence does not write to origin' "$up_before" "$(upstream_refs)"

# --- duplicate sources are merged once --------------------------------------
new_case merge-duplicate
expect_ok 'fixture: duplicate target' run_l --create-branch target --from 2022
expect_ok 'fixture: duplicate source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'dup content'
s1_tip=$(branch_tip s1)
run_l --merge-into target --merge s1 --merge s1 >"$OUT" 2>&1
expect_eq 'merge with a duplicate source exits 0' 0 "$?"
expect_eq 'duplicate source is applied once (fast-forward to its tip)' "$s1_tip" "$(branch_tip target)"
expect_eq 'duplicate-source merge brings in the content' 'dup content' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"
expect_eq 'duplicate source produces a single merge entry' 0 "$(git -C "$BR" rev-list --merges --count target 2>/dev/null || echo 0)"
expect_grep 'duplicate-source output reports one merged source' 'merged 1 source' "$OUT"
expect_merge_clean 'duplicate-source merge'

# --- conflict after an earlier clean source: atomic rollback ---------------
new_case merge-conflict
expect_ok 'fixture: conflict target' run_l --create-branch target --from 2022
expect_ok 'fixture: conflict clean source' run_l --create-branch s_clean --from 2022
expect_ok 'fixture: conflict conflicting source' run_l --create-branch s_conflict --from 2022
expect_ok 'fixture: conflict single-target' run_l --create-branch target2 --from 2022
# The targets touch base.txt, so a source that changes base.txt differently
# conflicts, while s_clean (a new file) still merges cleanly before it.
add_local_commit target base.txt 'target base change' 'target base commit'
add_local_commit target2 base.txt 'target2 base change' 'target2 base commit'
add_local_commit s_clean clean.txt 'clean content'
add_local_commit s_conflict base.txt 'conflicting change'
orig_tip=$(branch_tip target)
orig_tree=$(branch_tree target)
target2_tip=$(branch_tip target2)
clean_tip=$(branch_tip s_clean)
conflict_tip=$(branch_tip s_conflict)
refs_before=$(branch_refs)
up_before=$(upstream_refs)

run_l --merge-into target --merge s_clean --merge s_conflict >"$OUT" 2>&1
expect_eq 'merge with a conflict exits 4' 4 "$?"
expect_eq 'conflict leaves the target tip unchanged' "$orig_tip" "$(branch_tip target)"
expect_eq 'conflict leaves the target tree unchanged' "$orig_tree" "$(branch_tree target)"
if git -C "$BR" cat-file -e target:clean.txt 2>/dev/null; then
    fail 'conflict rolls back the earlier clean source (clean.txt not in target)'
else
    pass 'conflict rolls back the earlier clean source (clean.txt not in target)'
fi
expect_eq 'conflict leaves the clean source tip unchanged' "$clean_tip" "$(branch_tip s_clean)"
expect_eq 'conflict leaves the conflicting source tip unchanged' "$conflict_tip" "$(branch_tip s_conflict)"
expect_eq 'conflict changes no refs in the branch repository' "$refs_before" "$(branch_refs)"
expect_grep 'conflict output names the failed source' 's_conflict' "$OUT"
expect_grep 'conflict output names the target' 'target' "$OUT"
expect_grep_i 'conflict output says the target is unchanged' 'unchanged|nothing was changed|restored to' "$OUT"
expect_grep 'conflict output shows the original target tip' "${orig_tip:0:12}" "$OUT"
expect_merge_clean 'conflict rollback'
expect_eq 'conflict does not write to origin' "$up_before" "$(upstream_refs)"

# after the rollback the target is still usable for a clean merge
run_l --merge-into target --merge s_clean >"$OUT" 2>&1
expect_eq 'target can be merged cleanly after a rolled-back conflict' 0 "$?"
expect_eq 'clean merge after rollback brings in the content' 'clean content' "$(git -C "$BR" show target:clean.txt 2>/dev/null)"
expect_merge_clean 'clean merge after rollback'

# a conflict on the first (and only) source is also atomic
run_l --merge-into target2 --merge s_conflict >"$OUT" 2>&1
expect_eq 'single conflicting source exits 4' 4 "$?"
expect_eq 'single conflict leaves the target tip unchanged' "$target2_tip" "$(branch_tip target2)"
expect_grep 'single conflict output names the failed source' 's_conflict' "$OUT"
expect_merge_clean 'single conflict rollback'
expect_eq 'single conflict does not write to origin' "$up_before" "$(upstream_refs)"

# --- refusals ----------------------------------------------------------------
new_case merge-refusals
expect_ok 'fixture: refusal local t' run_l --create-branch t --from 2022
expect_ok 'fixture: refusal source s1' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 's1 content'
t_tip=$(branch_tip t)
s1_tip=$(branch_tip s1)
refs_before=$(branch_refs)
up_before=$(upstream_refs)

expect_rc 'merge into a missing local target is refused' 2 run_l --merge-into nope --merge s1
expect_grep_fixed 'missing-target refusal hints at --create-branch' '--create-branch' "$OUT"
if git -C "$BR" show-ref --verify refs/heads/nope >/dev/null 2>&1; then
    fail 'missing-target refusal creates no target branch'
else
    pass 'missing-target refusal creates no target branch'
fi
expect_merge_clean 'missing-target refusal'
expect_eq 'missing-target refusal changes no refs' "$refs_before" "$(branch_refs)"

expect_rc 'merge into a remote-only target is refused' 2 run_l --merge-into beta --merge s1
expect_grep_fixed 'remote-only-target refusal hints at --create-branch' '--create-branch' "$OUT"
if git -C "$BR" show-ref --verify refs/heads/beta >/dev/null 2>&1; then
    fail 'remote-only-target refusal creates no local beta branch'
else
    pass 'remote-only-target refusal creates no local beta branch'
fi
expect_eq 'remote-only-target refusal leaves local branches unchanged' "$t_tip" "$(branch_tip t)"

expect_rc 'merge with source == target is refused' 2 run_l --merge-into t --merge t
expect_eq 'source == target refusal leaves the target tip unchanged' "$t_tip" "$(branch_tip t)"
expect_eq 'source == target refusal leaves the source tip unchanged' "$s1_tip" "$(branch_tip s1)"
expect_grep_i 'source == target output says it is a self merge' 'itself|same' "$OUT"
expect_merge_clean 'source == target refusal'

expect_rc '--merge-into without any --merge is refused' 2 run_l --merge-into t
expect_rc '--merge without --merge-into is refused' 2 run_l --merge s1
expect_rc '--merge without a value is refused' 2 run_l --merge-into t --merge
expect_eq 'no-source refusals change no refs' "$refs_before" "$(branch_refs)"
expect_eq 'no-source refusals leave the target tip unchanged' "$t_tip" "$(branch_tip t)"
expect_merge_clean 'no-source refusals'

expect_rc 'merge from a missing source is refused with exit 4' 4 run_l --merge-into t --merge no-such-source
expect_grep 'missing-source failure says the branch was not found' 'not found' "$OUT"
expect_eq 'missing-source failure leaves the target tip unchanged' "$t_tip" "$(branch_tip t)"
expect_eq 'missing-source failure changes no refs' "$refs_before" "$(branch_refs)"
expect_merge_clean 'missing-source failure'

expect_rc 'merge from origin/NAME with a missing remote source fails with exit 4' 4 run_l --merge-into t --merge origin/no-such-remote
expect_eq 'missing origin/ source leaves the target tip unchanged' "$t_tip" "$(branch_tip t)"
expect_eq 'missing origin/ source changes no refs' "$refs_before" "$(branch_refs)"
expect_eq 'refusals and failed sources do not write to origin' "$up_before" "$(upstream_refs)"

# missing target / remote-only target in a completely fresh workspace
new_case merge-missing-target
up_before=$(upstream_refs)
run_l --merge-into nope --merge 2022 >"$OUT" 2>&1
expect_eq 'merge into a missing target in a fresh workspace exits 2' 2 "$?"
expect_grep_fixed 'fresh missing-target refusal hints at --create-branch' '--create-branch' "$OUT"
if git -C "$BR" show-ref --verify refs/heads/nope >/dev/null 2>&1; then
    fail 'fresh missing-target refusal creates no target branch'
else
    pass 'fresh missing-target refusal creates no target branch'
fi
expect_eq 'fresh missing-target refusal does not write to origin' "$up_before" "$(upstream_refs)"
run_l --merge-into beta --merge 2022 >"$OUT" 2>&1
expect_eq 'merge into a remote-only target in a fresh workspace exits 2' 2 "$?"
expect_grep_fixed 'fresh remote-only-target refusal hints at --create-branch' '--create-branch' "$OUT"
if git -C "$BR" show-ref --verify refs/heads/beta >/dev/null 2>&1; then
    fail 'fresh remote-only-target refusal creates no local target branch'
else
    pass 'fresh remote-only-target refusal creates no local target branch'
fi
expect_merge_clean 'fresh target refusals'
expect_eq 'fresh target refusals do not write to origin' "$up_before" "$(upstream_refs)"

# --- a merge needs no remote -------------------------------------------------
new_case merge-offline
expect_ok 'fixture: offline target' run_l --create-branch target --from 2022
expect_ok 'fixture: offline source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'offline merge content'
s1_tip=$(branch_tip s1)
up_before=$(upstream_refs)
REPO_URL="$CASE/no-such-remote"
run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'local-source merge succeeds with an unreachable remote' 0 "$?"
expect_eq 'offline merge fast-forwards to the local source tip' "$s1_tip" "$(branch_tip target)"
expect_eq 'offline merge brings in the content' 'offline merge content' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"
expect_merge_clean 'offline merge'
expect_eq 'offline merge does not write to origin' "$up_before" "$(upstream_refs)"

# --- missing git identity is a clean failure ---------------------------------
new_case merge-identity
expect_ok 'fixture: identity target' run_l --create-branch target --from 2022
expect_ok 'fixture: identity source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'identity content'
orig_tip=$(branch_tip target)
refs_before=$(branch_refs)
up_before=$(upstream_refs)
EXTRA_ENV=(
    GIT_AUTHOR_NAME=
    GIT_AUTHOR_EMAIL=
    GIT_COMMITTER_NAME=
    GIT_COMMITTER_EMAIL=
    GIT_CONFIG_NOSYSTEM=1
    GIT_CONFIG_GLOBAL=/dev/null
)
run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'merge without a git identity exits 4' 4 "$?"
EXTRA_ENV=()
expect_eq 'missing-identity failure leaves the target tip unchanged' "$orig_tip" "$(branch_tip target)"
expect_eq 'missing-identity failure changes no refs' "$refs_before" "$(branch_refs)"
expect_grep_i 'missing-identity failure explains the missing identity' 'identity|user\.name|user\.email' "$OUT"
expect_merge_clean 'missing-identity failure'
expect_eq 'missing-identity failure does not write to origin' "$up_before" "$(upstream_refs)"

# --- mutation lock: exit 75 when busy ---------------------------------------
new_case merge-lock
expect_ok 'fixture: lock target' run_l --create-branch target --from 2022
expect_ok 'fixture: lock source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'lock content'
orig_tip=$(branch_tip target)
exec 8>"${BR}.lock"
if flock -n 8; then
    run_l --merge-into target --merge s1 >"$OUT" 2>&1
    expect_eq 'merge exits 75 while the branch-repository lock is held' 75 "$?"
    expect_grep_i 'busy-lock output explains the lock' 'lock|another local branch operation' "$OUT"
    expect_eq 'busy-lock refusal leaves the target tip unchanged' "$orig_tip" "$(branch_tip target)"
    expect_merge_clean 'busy-lock refusal'
else
    fail 'fixture: could not hold the branch-repository lock'
fi
exec 8>&-

# --- create-branch also takes the mutation lock -----------------------------
new_case create-lock
expect_ok 'fixture: lock-test base branch' run_l --create-branch base --from 2022
refs_before=$(branch_refs)
exec 8>"${BR}.lock"
if flock -n 8; then
    run_l --create-branch locked-new --from base >"$OUT" 2>&1
    expect_eq 'create-branch exits 75 while the branch-repository lock is held' 75 "$?"
    expect_grep_i 'create-branch busy-lock output explains the lock' 'lock|another local branch operation' "$OUT"
    if git -C "$BR" show-ref --verify refs/heads/locked-new >/dev/null 2>&1; then
        fail 'busy-lock create-branch creates no new branch'
    else
        pass 'busy-lock create-branch creates no new branch'
    fi
    expect_eq 'busy-lock create-branch changes no refs' "$refs_before" "$(branch_refs)"
else
    fail 'fixture: could not hold the branch-repository lock for create-branch'
fi
exec 8>&-

# --- merge refuses a target that is checked out in a user worktree ----------
new_case merge-user-worktree
expect_ok 'fixture: user-worktree target' run_l --create-branch target --from 2022
expect_ok 'fixture: user-worktree source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'user worktree merge content'
orig_tip=$(branch_tip target)
s1_tip=$(branch_tip s1)
up_before=$(upstream_refs)
USER_WT="$CASE/user-worktree"
if git -C "$BR" worktree add --quiet "$USER_WT" target >"$OUT" 2>&1 \
        && [ "$(git -C "$USER_WT" rev-parse --abbrev-ref HEAD 2>/dev/null)" = target ]; then
    pass 'fixture: user worktree on target created'
else
    fail 'fixture: user worktree on target created'
fi

run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'merge into a branch checked out in a user worktree is refused' 2 "$?"
expect_grep 'user-worktree refusal explains the target is checked out elsewhere' 'checked out in another worktree' "$OUT"
expect_grep_fixed 'user-worktree refusal names the user worktree path' "$USER_WT" "$OUT"
expect_grep_fixed 'user-worktree refusal says the target was not changed' 'TARGET was not changed' "$OUT"
expect_eq 'user-worktree refusal leaves the target tip unchanged' "$orig_tip" "$(branch_tip target)"
expect_eq 'user-worktree refusal leaves the user worktree at the original commit' "$orig_tip" "$(git -C "$USER_WT" rev-parse HEAD 2>/dev/null)"
expect_eq 'user-worktree refusal leaves the user worktree on the target branch' 'target' "$(git -C "$USER_WT" rev-parse --abbrev-ref HEAD 2>/dev/null)"
expect_eq 'user-worktree refusal leaves the user worktree clean' "" "$(git -C "$USER_WT" status --porcelain 2>/dev/null)"
expect_eq 'user-worktree refusal leaves the source tip unchanged' "$s1_tip" "$(branch_tip s1)"
git -C "$BR" worktree list --porcelain >"$CASE/worktrees.txt" 2>/dev/null
expect_grep_fixed 'user-worktree refusal keeps the user worktree listed' "worktree $USER_WT" "$CASE/worktrees.txt"
expect_eq 'user-worktree refusal does not add the tool merge worktree' 2 "$(grep -c '^worktree ' "$CASE/worktrees.txt" 2>/dev/null || true)"
expect_no_file 'user-worktree refusal leaves no legacy .merge-worktree' "${BR}.merge-worktree"
expect_no_merge_temp 'user-worktree refusal leaves no .m2tw-merge.* temp worktree dirs'
expect_eq 'user-worktree refusal does not write to origin' "$up_before" "$(upstream_refs)"

# after removing the user worktree the same merge succeeds
if git -C "$BR" worktree remove "$USER_WT" >"$OUT" 2>&1 && [ ! -e "$USER_WT" ]; then
    pass 'fixture: user worktree removed'
else
    fail 'fixture: user worktree removed'
fi
run_l --merge-into target --merge s1 >"$OUT" 2>&1
expect_eq 'merge succeeds after the user worktree is removed' 0 "$?"
expect_eq 'merge after user-worktree removal fast-forwards to the source tip' "$s1_tip" "$(branch_tip target)"
expect_eq 'merge after user-worktree removal brings in the content' 'user worktree merge content' "$(git -C "$BR" show target:s1.txt 2>/dev/null)"
expect_merge_clean 'merge after user-worktree removal'
expect_eq 'merge after user-worktree removal does not write to origin' "$up_before" "$(upstream_refs)"

# ===========================================================================
# 4b. branch-repository edge cases
# ===========================================================================
printf '\n--- branch-repository edge cases ---\n'

# --- an existing EMPTY M2TW_BRANCH_REPO dir: list is read-only, create inits --
new_case empty-branch-repo-dir
mkdir -p "$BR"
JSON="$CASE/empty-list.json"
ERR="$CASE/empty-list.err"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq 'existing empty branch-repo dir: --branch-list --json exits 0' 0 "$?"
expect_bl_valid 'existing empty branch-repo dir: list JSON is valid' "$JSON"
expect_eq 'existing empty branch-repo dir: branch_repo_exists is false' false "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'existing empty branch-repo dir: local is []' "" "$(bl_local "$JSON")"
expect_eq 'existing empty branch-repo dir: branch_repo is the configured path' "$BR" "$(bl_get field "$JSON" branch_repo)"
expect_eq 'existing empty branch-repo dir: remote list still works' "$(printf '2022\nbeta\nfeature\ngamma')" "$(bl_remote_names "$JSON")"
expect_eq 'existing empty branch-repo dir: --branch-list leaves the dir empty' "" "$(ls -A "$BR" 2>/dev/null)"
expect_ok 'existing empty branch-repo dir: --create-branch initializes the bare repo in place' run_l --create-branch x --from 2022
expect_eq 'existing empty branch-repo dir: repo is now a valid bare repository' true "$(git -C "$BR" rev-parse --is-bare-repository 2>/dev/null)"
expect_eq 'existing empty branch-repo dir: created branch is at the remote 2022 tip' "$(upstream_tip 2022)" "$(branch_tip x)"
JSON="$CASE/init-list.json"
run_l --branch-list --json >"$JSON" 2>"$ERR"
expect_eq 'existing empty branch-repo dir: list after init exits 0' 0 "$?"
expect_bl_valid 'existing empty branch-repo dir: list after init JSON is valid' "$JSON"
expect_eq 'existing empty branch-repo dir: branch_repo_exists is true after init' true "$(bl_get field "$JSON" branch_repo_exists)"
expect_eq 'existing empty branch-repo dir: local list has the new branch' 'x' "$(bl_local_names "$JSON")"

# --- an unreadable M2TW_BRANCH_REPO is a clear exit-4 error ------------------
new_case unreadable-branch-repo
expect_ok 'fixture: unreadable-branch-repo target' run_l --create-branch target --from 2022
expect_ok 'fixture: unreadable-branch-repo source' run_l --create-branch s1 --from 2022
add_local_commit s1 s1.txt 'unreadable merge content'
refs_before=$(branch_refs)
target_tip=$(branch_tip target)
if [ "$(id -u)" -eq 0 ]; then
    pass 'unreadable branch-repo checks skipped (running as root; chmod 000 is still readable)'
else
    ORIG_MODE=$(stat -c '%a' "$BR")
    UNREADABLE_DIR="$BR"
    chmod 000 "$BR"
    expect_rc_log 'unreadable branch repo: --branch-list --json exits 4' 4 "$CASE/unreadable-list.log" run_l --branch-list --json
    expect_grep 'unreadable branch repo: list error says not readable' 'not readable' "$CASE/unreadable-list.log"
    expect_grep 'unreadable branch repo: list error says permission denied' 'permission denied' "$CASE/unreadable-list.log"
    expect_no_grep 'unreadable branch repo: list error is not the non-bare message' 'not a bare git repository' "$CASE/unreadable-list.log"
    expect_rc_log 'unreadable branch repo: --create-branch exits 4' 4 "$CASE/unreadable-create.log" run_l --create-branch newone --from 2022
    expect_grep 'unreadable branch repo: create error says not readable' 'not readable' "$CASE/unreadable-create.log"
    expect_grep 'unreadable branch repo: create error says permission denied' 'permission denied' "$CASE/unreadable-create.log"
    expect_no_grep 'unreadable branch repo: create error is not the non-bare message' 'not a bare git repository' "$CASE/unreadable-create.log"
    expect_rc_log 'unreadable branch repo: --merge-into exits 4' 4 "$CASE/unreadable-merge.log" run_l --merge-into target --merge s1
    expect_grep 'unreadable branch repo: merge error says not readable' 'not readable' "$CASE/unreadable-merge.log"
    expect_grep 'unreadable branch repo: merge error says permission denied' 'permission denied' "$CASE/unreadable-merge.log"
    expect_no_grep 'unreadable branch repo: merge error is not the non-bare message' 'not a bare git repository' "$CASE/unreadable-merge.log"
    chmod "$ORIG_MODE" "$BR"
    UNREADABLE_DIR=""
    if [ -r "$BR" ] && [ -x "$BR" ]; then
        pass 'unreadable branch repo: permissions restored'
    else
        fail 'unreadable branch repo: permissions restored'
    fi
    expect_eq 'unreadable branch repo: refusals leave branch-repo refs unchanged' "$refs_before" "$(branch_refs)"
    expect_eq 'unreadable branch repo: merge refusal leaves the target tip unchanged' "$target_tip" "$(branch_tip target)"
    if git -C "$BR" show-ref --verify refs/heads/newone >/dev/null 2>&1; then
        fail 'unreadable branch repo: create refusal creates no branch'
    else
        pass 'unreadable branch repo: create refusal creates no branch'
    fi
fi

# --- ref-namespace collisions are name refusals (exit 2), not git failures --
new_case create-hierarchy
expect_ok 'fixture: hierarchy create foo/bar' run_l --create-branch foo/bar --from 2022
expect_ok 'fixture: hierarchy create bb' run_l --create-branch bb --from 2022
refs_before=$(branch_refs)
up_before=$(upstream_refs)
for bad in foo foo/bar/baz bb/child; do
    expect_rc "hierarchy collision '$bad' is refused with exit 2" 2 run_l --create-branch "$bad" --from 2022
    expect_grep "hierarchy collision '$bad' explains the hierarchy" 'branch names form a hierarchy' "$OUT"
    if git -C "$BR" show-ref --verify "refs/heads/$bad" >/dev/null 2>&1; then
        fail "hierarchy collision '$bad' creates no new branch"
    else
        pass "hierarchy collision '$bad' creates no new branch"
    fi
done
expect_eq 'hierarchy collisions change no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'hierarchy collisions do not write to origin' "$up_before" "$(upstream_refs)"

# ===========================================================================
# 4c. one-step --create-branch NAME [--from BASE] [--merge SOURCE ...]
# ===========================================================================
printf '\n--- one-step --create-branch --merge ---\n'

# --- clean create+merge: FF source + already-up-to-date source, exact output --
new_case create-merge-clean
expect_ok 'fixture: create-merge local loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content' 'loc commit'
loc_tip=$(branch_tip loc)
base_tip=$(upstream_tip 2022)
up_before=$(upstream_refs)
run_l --create-branch feat --from 2022 --merge loc --merge 2022 >"$CASE/create-merge.log" 2>&1
rc=$?
OUT="$CASE/create-merge.log"
expect_eq 'create+merge clean exits 0' 0 "$rc"
feat_tip=$(branch_tip feat)
expect_eq 'create+merge fast-forwards the new branch to the source tip' "$loc_tip" "$feat_tip"
expect_eq 'create+merge fast-forward records no merge commit' 0 "$(git -C "$BR" rev-list --merges --count feat 2>/dev/null || echo 0)"
expect_eq 'create+merge new branch contains the merged content' 'loc content' "$(git -C "$BR" show feat:loc.txt 2>/dev/null)"
expect_eq 'create+merge new branch contains the base content' 'base content' "$(git -C "$BR" show feat:base.txt 2>/dev/null)"
expect_ancestor 'create+merge merged source tip is an ancestor of the new branch' "$loc_tip" feat
expect_grep_fixed 'create+merge prints the created line' "created local branch 'feat' at ${base_tip:0:12} (base: remote 2022 @ ${base_tip:0:8})" "$CASE/create-merge.log"
expect_grep_fixed 'create+merge prints the merged source line' "source 'loc': merged" "$CASE/create-merge.log"
expect_grep_fixed 'create+merge prints the up-to-date source line' "source '2022': already up to date" "$CASE/create-merge.log"
expect_grep_fixed 'create+merge summary names the new branch' "merged 1 source(s) into new branch 'feat' (1 already up to date)" "$CASE/create-merge.log"
expect_grep_fixed 'create+merge prints the merged detail line' '  merged: loc' "$CASE/create-merge.log"
expect_grep_fixed 'create+merge prints the up-to-date detail line' '  already up to date: 2022' "$CASE/create-merge.log"
expect_grep_fixed 'create+merge prints the new tip' "new tip: ${feat_tip:0:12}" "$CASE/create-merge.log"
expect_no_grep 'create+merge new tip has no (was ...) suffix' '\(was ' "$CASE/create-merge.log"
expect_eq 'create+merge local-only line is last' "[m2tw] local only: nothing was pushed. Build it with: m2tw-latest-build --branch 'feat'" "$(tail -n 1 "$CASE/create-merge.log")"
expect_eq 'create+merge new branch has no branch.<name>.remote tracking' '' "$(git -C "$BR" config --get branch.feat.remote 2>/dev/null || true)"
expect_eq 'create+merge new branch has no branch.<name>.merge tracking' '' "$(git -C "$BR" config --get branch.feat.merge 2>/dev/null || true)"
if git -C "$BR" rev-parse --abbrev-ref 'feat@{upstream}' >/dev/null 2>&1; then
    fail 'create+merge new branch has no upstream'
else
    pass 'create+merge new branch has no upstream'
fi
expect_eq 'create+merge does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge clean'

# --- sources merge in CLI order; non-FF merge commit message ------------------
new_case create-merge-nonff
expect_ok 'fixture: create-merge-nonff loc1' run_l --create-branch loc1 --from 2022
add_local_commit loc1 loc1.txt 'loc1 content' 'loc1 commit'
loc1_tip=$(branch_tip loc1)
expect_ok 'fixture: create-merge-nonff loc2' run_l --create-branch loc2 --from 2022
add_local_commit loc2 loc2.txt 'loc2 content' 'loc2 commit'
loc2_tip=$(branch_tip loc2)
base_tip=$(upstream_tip 2022)
up_before=$(upstream_refs)
run_l --create-branch feat --from 2022 --merge loc2 --merge loc1 >"$CASE/nonff.log" 2>&1
rc=$?
OUT="$CASE/nonff.log"
expect_eq 'create+merge two diverged sources exits 0' 0 "$rc"
feat_tip=$(branch_tip feat)
expect_grep_fixed 'create+merge prints the created line at the base tip' "created local branch 'feat' at ${base_tip:0:12} (base: remote 2022 @ ${base_tip:0:8})" "$CASE/nonff.log"
expect_grep_fixed 'create+merge prints the first source in CLI order as merged' "source 'loc2': merged" "$CASE/nonff.log"
expect_grep_fixed 'create+merge prints the second source as merged' "source 'loc1': merged" "$CASE/nonff.log"
expect_grep_fixed 'create+merge prints the merged sources in CLI order' '  merged: loc2 loc1' "$CASE/nonff.log"
expect_grep_fixed 'create+merge counts both merged sources' "merged 2 source(s) into new branch 'feat' (0 already up to date)" "$CASE/nonff.log"
expect_no_grep 'create+merge omits the empty up-to-date detail line' 'already up to date:' "$CASE/nonff.log"
expect_grep_fixed 'create+merge prints the new merged tip' "new tip: ${feat_tip:0:12}" "$CASE/nonff.log"
expect_eq 'create+merge makes a merge commit for the second source with the resolved name' "Merge branch 'loc1' into feat" "$(git -C "$BR" log -1 --format='%s' feat 2>/dev/null)"
expect_eq 'create+merge new branch contains loc1 content' 'loc1 content' "$(git -C "$BR" show feat:loc1.txt 2>/dev/null)"
expect_eq 'create+merge new branch contains loc2 content' 'loc2 content' "$(git -C "$BR" show feat:loc2.txt 2>/dev/null)"
expect_ancestor 'create+merge first source tip is an ancestor of the new branch' "$loc2_tip" feat
expect_ancestor 'create+merge second source tip is an ancestor of the new branch' "$loc1_tip" feat
expect_eq 'create+merge two sources produces one merge commit' 1 "$(git -C "$BR" rev-list --merges --count feat 2>/dev/null || echo 0)"
expect_eq 'create+merge does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge two diverged sources'

# --- all sources already up to date: new branch stays at the base tip --------
new_case create-merge-uptodate
base_tip=$(upstream_tip 2022)
up_before=$(upstream_refs)
run_l --create-branch feat --from 2022 --merge 2022 >"$CASE/uptodate.log" 2>&1
rc=$?
OUT="$CASE/uptodate.log"
expect_eq 'create+merge all up to date exits 0' 0 "$rc"
expect_eq 'create+merge all up to date leaves the new branch at the base tip' "$base_tip" "$(branch_tip feat)"
expect_grep_fixed 'create+merge all up to date prints the source line' "source '2022': already up to date" "$CASE/uptodate.log"
expect_grep_fixed 'create+merge all up to date summary counts 0 merged and 1 up to date' "merged 0 source(s) into new branch 'feat' (1 already up to date)" "$CASE/uptodate.log"
expect_grep_fixed 'create+merge all up to date prints the up-to-date detail line' '  already up to date: 2022' "$CASE/uptodate.log"
expect_no_grep 'create+merge all up to date omits the empty merged detail line' 'merged: ' "$CASE/uptodate.log"
expect_grep_fixed 'create+merge all up to date prints the base tip as the new tip' "new tip: ${base_tip:0:12}" "$CASE/uptodate.log"
expect_no_grep 'create+merge all up to date new tip has no (was ...) suffix' '\(was ' "$CASE/uptodate.log"
expect_eq 'create+merge all up to date local-only line is last' "[m2tw] local only: nothing was pushed. Build it with: m2tw-latest-build --branch 'feat'" "$(tail -n 1 "$CASE/uptodate.log")"
expect_eq 'create+merge all up to date does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge all up to date'

# --- origin/NAME source prints the resolved name; only identical strings dedupe
new_case create-merge-origin-source
base_gamma=$(upstream_tip gamma)
beta_tip=$(upstream_tip beta)
up_before=$(upstream_refs)
run_l --create-branch feat --from gamma --merge origin/beta >"$CASE/origin-source.log" 2>&1
rc=$?
OUT="$CASE/origin-source.log"
expect_eq 'create+merge with an origin/ source exits 0' 0 "$rc"
expect_grep_fixed 'create+merge origin/ source prints the resolved name' "source 'beta': merged" "$CASE/origin-source.log"
expect_no_grep 'create+merge origin/ source does not print origin/ in the source line' "source 'origin/beta'" "$CASE/origin-source.log"
expect_grep_fixed 'create+merge origin/ source summary' "merged 1 source(s) into new branch 'feat' (0 already up to date)" "$CASE/origin-source.log"
expect_grep_fixed 'create+merge origin/ source merged detail' '  merged: beta' "$CASE/origin-source.log"
expect_no_grep 'create+merge origin/ source omits the empty up-to-date detail line' 'already up to date:' "$CASE/origin-source.log"
expect_eq 'create+merge origin/ source merge commit uses the resolved name' "Merge branch 'beta' into feat" "$(git -C "$BR" log -1 --format='%s' feat 2>/dev/null)"
expect_eq 'create+merge origin/ source new branch has beta content' 'beta content' "$(git -C "$BR" show feat:beta.txt 2>/dev/null)"
expect_eq 'create+merge origin/ source new branch has gamma base content' 'gamma content' "$(git -C "$BR" show feat:gamma.txt 2>/dev/null)"
expect_ancestor 'create+merge origin/ source beta tip is an ancestor' "$beta_tip" feat
expect_ancestor 'create+merge origin/ source gamma base tip is an ancestor' "$base_gamma" feat
if [ "$(branch_tip feat)" != "$beta_tip" ]; then
    pass 'create+merge origin/ source into a diverged base creates a merge commit'
else
    fail 'create+merge origin/ source into a diverged base creates a merge commit'
fi
expect_eq 'create+merge origin/ source does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge origin/ source'

run_l --create-branch feat2 --from 2022 --merge origin/beta --merge beta >"$CASE/dedupe.log" 2>&1
rc=$?
OUT="$CASE/dedupe.log"
expect_eq 'create+merge origin/beta + beta (different source strings) exits 0' 0 "$rc"
expect_eq 'create+merge origin/beta + beta prints two source lines' 2 "$(grep -cF "source 'beta':" "$CASE/dedupe.log" 2>/dev/null || true)"
expect_grep_fixed 'create+merge origin/beta + beta first source is merged' "source 'beta': merged" "$CASE/dedupe.log"
expect_grep_fixed 'create+merge origin/beta + beta second source is already up to date' "source 'beta': already up to date" "$CASE/dedupe.log"
expect_grep_fixed 'create+merge origin/beta + beta summary counts 1 merged and 1 up to date' "merged 1 source(s) into new branch 'feat2' (1 already up to date)" "$CASE/dedupe.log"
expect_grep_fixed 'create+merge origin/beta + beta merged detail' '  merged: beta' "$CASE/dedupe.log"
expect_grep_fixed 'create+merge origin/beta + beta up-to-date detail' '  already up to date: beta' "$CASE/dedupe.log"
expect_eq 'create+merge origin/beta + beta fast-forwards to the remote beta tip' "$beta_tip" "$(branch_tip feat2)"
expect_eq 'create+merge origin/beta + beta new branch has beta content' 'beta content' "$(git -C "$BR" show feat2:beta.txt 2>/dev/null)"
expect_eq 'create+merge origin/beta + beta does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge origin/beta + beta'

# identical source strings are deduplicated (merged once)
run_l --create-branch feat3 --from 2022 --merge beta --merge beta >"$CASE/dedupe-identical.log" 2>&1
rc=$?
OUT="$CASE/dedupe-identical.log"
expect_eq 'create+merge with identical source strings exits 0' 0 "$rc"
expect_eq 'create+merge identical source strings print one source line' 1 "$(grep -cF "source 'beta':" "$CASE/dedupe-identical.log" 2>/dev/null || true)"
expect_grep_fixed 'create+merge identical source strings summary counts 1 merged and 0 up to date' "merged 1 source(s) into new branch 'feat3' (0 already up to date)" "$CASE/dedupe-identical.log"
expect_grep_fixed 'create+merge identical source strings merged detail' '  merged: beta' "$CASE/dedupe-identical.log"
expect_no_grep 'create+merge identical source strings omit the empty up-to-date detail line' 'already up to date:' "$CASE/dedupe-identical.log"
expect_eq 'create+merge identical source strings fast-forward to the remote beta tip' "$beta_tip" "$(branch_tip feat3)"
expect_eq 'create+merge identical source strings do not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge identical source strings'

# --- atomic conflict: the new branch is deleted again, nothing is changed ----
new_case create-merge-conflict
expect_ok 'fixture: create-merge base_mod' run_l --create-branch base_mod --from 2022
add_local_commit base_mod base.txt 'base mod content' 'base mod commit'
base_mod_tip=$(branch_tip base_mod)
expect_ok 'fixture: create-merge c_clean' run_l --create-branch c_clean --from 2022
add_local_commit c_clean clean.txt 'clean content' 'c_clean commit'
clean_tip=$(branch_tip c_clean)
expect_ok 'fixture: create-merge c_conflict' run_l --create-branch c_conflict --from 2022
add_local_commit c_conflict base.txt 'conflicting change' 'c_conflict commit'
conflict_tip=$(branch_tip c_conflict)
refs_before=$(branch_refs)
up_before=$(upstream_refs)
run_l --create-branch bad --from base_mod --merge c_clean --merge c_conflict >"$CASE/conflict.log" 2>&1
rc=$?
OUT="$CASE/conflict.log"
expect_eq 'create+merge with a conflict exits 4' 4 "$rc"
expect_grep_fixed 'create+merge conflict output shows the earlier clean source merged' "source 'c_clean': merged" "$CASE/conflict.log"
expect_grep_fixed 'create+merge conflict names the failed source and the new branch' "auto-merge failed for source 'c_conflict' into new branch 'bad'" "$CASE/conflict.log"
expect_grep_fixed 'create+merge conflict title says the new branch was removed' 'the new branch was removed and NOTHING was changed' "$CASE/conflict.log"
expect_grep_fixed 'create+merge conflict rollback hint says the new branch was removed again' "New local branch 'bad' was removed again; nothing was changed." "$CASE/conflict.log"
expect_grep_fixed 'create+merge conflict hint says only clean merges are performed' 'Only clean/auto-merge-able merges are performed' "$CASE/conflict.log"
expect_grep_fixed 'create+merge conflict hint points at --branch-list' 'Inspect the source branch: m2tw-latest-build --branch-list' "$CASE/conflict.log"
expect_grep 'create+merge conflict output includes the git merge output' 'CONFLICT|Merge conflict' "$CASE/conflict.log"
if git -C "$BR" show-ref --verify refs/heads/bad >/dev/null 2>&1; then
    fail 'create+merge conflict removes the new branch'
else
    pass 'create+merge conflict removes the new branch'
fi
expect_eq 'create+merge conflict leaves the base branch tip unchanged' "$base_mod_tip" "$(branch_tip base_mod)"
expect_eq 'create+merge conflict leaves the clean source tip unchanged' "$clean_tip" "$(branch_tip c_clean)"
expect_eq 'create+merge conflict leaves the conflicting source tip unchanged' "$conflict_tip" "$(branch_tip c_conflict)"
if git -C "$BR" cat-file -e base_mod:clean.txt 2>/dev/null; then
    fail 'create+merge conflict discards the earlier clean source content from the remaining branches'
else
    pass 'create+merge conflict discards the earlier clean source content from the remaining branches'
fi
expect_eq 'create+merge conflict changes no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'create+merge conflict does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge conflict rollback'

# a single conflicting source is equally atomic
run_l --create-branch bad2 --from base_mod --merge c_conflict >"$CASE/conflict-single.log" 2>&1
rc=$?
OUT="$CASE/conflict-single.log"
expect_eq 'create+merge with a single conflicting source exits 4' 4 "$rc"
expect_grep_fixed 'create+merge single conflict names the failed source and new branch' "auto-merge failed for source 'c_conflict' into new branch 'bad2'" "$CASE/conflict-single.log"
expect_grep_fixed 'create+merge single conflict says the new branch was removed again' "New local branch 'bad2' was removed again; nothing was changed." "$CASE/conflict-single.log"
if git -C "$BR" show-ref --verify refs/heads/bad2 >/dev/null 2>&1; then
    fail 'create+merge single conflict removes the new branch'
else
    pass 'create+merge single conflict removes the new branch'
fi
expect_eq 'create+merge single conflict changes no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_merge_clean 'create+merge single conflict rollback'

# --- missing/unresolvable source: the new branch is not created at all ------
new_case create-merge-missing
expect_ok 'fixture: create-merge-missing loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content' 'loc commit'
refs_before=$(branch_refs)
up_before=$(upstream_refs)
run_l --create-branch miss --from 2022 --merge loc --merge no-such >"$CASE/missing-source.log" 2>&1
rc=$?
OUT="$CASE/missing-source.log"
expect_eq 'create+merge with a missing source exits 4' 4 "$rc"
expect_grep_fixed 'create+merge missing source reports the missing branch' "branch 'no-such' was not found" "$CASE/missing-source.log"
expect_grep_fixed 'create+merge missing source hints at --branch-list' 'List branches with: m2tw-latest-build --branch-list' "$CASE/missing-source.log"
expect_grep_fixed 'create+merge missing source hints at creating from an existing base' 'Create a local branch from an existing base first: --create-branch NAME --from BASE' "$CASE/missing-source.log"
expect_grep_fixed 'create+merge missing source says the new branch was not created' "New local branch 'miss' was not created." "$CASE/missing-source.log"
expect_no_grep 'create+merge missing source does not merge the earlier clean source' "source 'loc'" "$CASE/missing-source.log"
if git -C "$BR" show-ref --verify refs/heads/miss >/dev/null 2>&1; then
    fail 'create+merge missing source creates no new branch'
else
    pass 'create+merge missing source creates no new branch'
fi
expect_eq 'create+merge missing source changes no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'create+merge missing source does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge missing source'

run_l --create-branch missbase --from no-such-base --merge loc >"$CASE/missing-base.log" 2>&1
rc=$?
OUT="$CASE/missing-base.log"
expect_eq 'create+merge with a missing base exits 4' 4 "$rc"
expect_grep_fixed 'create+merge missing base reports the missing branch' "branch 'no-such-base' was not found" "$CASE/missing-base.log"
expect_grep_fixed 'create+merge missing base says the new branch was not created' "New local branch 'missbase' was not created." "$CASE/missing-base.log"
if git -C "$BR" show-ref --verify refs/heads/missbase >/dev/null 2>&1; then
    fail 'create+merge missing base creates no new branch'
else
    pass 'create+merge missing base creates no new branch'
fi
expect_eq 'create+merge missing base changes no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'create+merge missing base does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge missing base'

REPO_URL="$CASE/no-such-remote"
run_l --create-branch missremote --from loc --merge origin/2022 >"$CASE/missing-remote.log" 2>&1
rc=$?
OUT="$CASE/missing-remote.log"
expect_eq 'create+merge with an unreachable remote source exits 4' 4 "$rc"
expect_grep_fixed 'create+merge unreachable remote reports the query failure' "cannot query the remote repository for branch '2022'" "$CASE/missing-remote.log"
expect_grep_fixed 'create+merge unreachable remote says the new branch was not created' "New local branch 'missremote' was not created." "$CASE/missing-remote.log"
if git -C "$BR" show-ref --verify refs/heads/missremote >/dev/null 2>&1; then
    fail 'create+merge unreachable remote creates no new branch'
else
    pass 'create+merge unreachable remote creates no new branch'
fi
expect_eq 'create+merge unreachable remote changes no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'create+merge unreachable remote does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge unreachable remote'

# a fetch failure while resolving the base/source also says "not created"
REPO_URL=""
FAKEBIN="$CASE/fakebin"
mkdir -p "$FAKEBIN"
REAL_GIT=$(command -v git)
cat >"$FAKEBIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [ "\$a" = fetch ]; then
        printf 'fatal: simulated fetch failure\n' >&2
        exit 128
    fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAKEBIN/git"
EXTRA_ENV=(PATH="$FAKEBIN:$PATH")
run_l --create-branch missfetch --from 2022 --merge loc >"$CASE/fetch-failure.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/fetch-failure.log"
expect_eq 'create+merge with a fetch failure exits 4' 4 "$rc"
expect_grep_fixed 'create+merge fetch failure reports the failed fetch' "cannot fetch remote branch '2022'" "$CASE/fetch-failure.log"
expect_grep_fixed 'create+merge fetch failure says the new branch was not created' "New local branch 'missfetch' was not created." "$CASE/fetch-failure.log"
if git -C "$BR" show-ref --verify refs/heads/missfetch >/dev/null 2>&1; then
    fail 'create+merge fetch failure creates no new branch'
else
    pass 'create+merge fetch failure creates no new branch'
fi
expect_eq 'create+merge fetch failure changes no branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'create+merge fetch failure does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge fetch failure'

# --- refusals: self-source, invalid source, usage errors --------------------
new_case create-merge-refusals
up_before=$(upstream_refs)
# plain self-source validation runs before lock/ensure/name checks: nothing is created
expect_rc 'create+merge with the new branch as its own source is refused' 2 run_l --create-branch selfy --from 2022 --merge selfy
expect_grep_fixed 'create+merge self-source refusal says self merge' "cannot merge branch 'selfy' into itself" "$OUT"
expect_no_file 'create+merge self-source refusal creates no branch repository' "$BR"
expect_no_file 'create+merge self-source refusal creates no lock' "${BR}.lock"
expect_eq 'create+merge self-source refusal leaves the state dir untouched' '' "$(ls -A "$ST" 2>/dev/null)"
expect_no_merge_temp 'create+merge self-source refusal leaves no temp worktree'

# invalid source name is refused before any repo/lock
expect_rc 'create+merge with an invalid source name is refused' 2 run_l --create-branch badsrc --from 2022 --merge 'bad..x'
expect_grep_fixed 'create+merge invalid source refusal names the source' 'invalid source branch name: bad..x' "$OUT"
expect_no_file 'create+merge invalid source refusal creates no branch repository' "$BR"
expect_no_file 'create+merge invalid source refusal creates no lock' "${BR}.lock"

# --merge usage errors (v0.0029 message) and unchanged combinations
expect_rc '--merge without --create-branch/--merge-into is still refused' 2 run_l --merge 2022
expect_grep_fixed '--merge misuse names the valid commands' '--merge is only valid with --create-branch, --merge-into or --merge-remote' "$OUT"
expect_rc '--branch-list --merge is refused' 2 run_l --branch-list --merge 2022
expect_grep_fixed '--branch-list --merge misuse names the valid commands' '--merge is only valid with --create-branch, --merge-into or --merge-remote' "$OUT"
expect_rc '--from with --merge-into is still refused' 2 run_l --merge-into t --from 2022 --merge 2022
expect_grep_fixed '--from with --merge-into error is unchanged' '--from is only valid with --create-branch' "$OUT"
expect_rc '--branch with --create-branch is still refused' 2 run_l --branch 2022 --create-branch x --from 2022
expect_grep_fixed '--branch with --create-branch error is unchanged' '--branch/--branches cannot be combined with --create-branch' "$OUT"
expect_rc '--merge-into without --merge is still refused' 2 run_l --merge-into t
expect_no_file 'usage refusals create no branch repository' "$BR"

# self-source validation beats the "already exists" name check
expect_ok 'fixture: create-merge existing' run_l --create-branch existing --from 2022
existing_tip=$(branch_tip existing)
expect_rc 'create+merge existing + self-source is refused as a self-merge' 2 run_l --create-branch existing --from 2022 --merge existing
expect_grep_fixed 'create+merge existing + self-source says self merge' "cannot merge branch 'existing' into itself" "$OUT"
expect_no_grep 'create+merge existing + self-source is not the already-exists error' 'already exists' "$OUT"
expect_eq 'create+merge existing + self-source leaves the existing tip unchanged' "$existing_tip" "$(branch_tip existing)"
expect_eq 'create+merge existing + self-source does not write to origin' "$up_before" "$(upstream_refs)"

# --- origin/NEW-NAME: remote-name collision still beats source resolution ----
new_case create-merge-origin-collision clone-upstream
add_upstream_branch foo 2022 foo-remote.txt 'remote foo content' 'remote foo commit'
up_before=$(upstream_refs)
run_l --create-branch foo --from 2022 --merge origin/foo >"$CASE/collision.log" 2>&1
rc=$?
OUT="$CASE/collision.log"
expect_eq 'create+merge origin/NEW with remote NEW existing fails with the collision (exit 2)' 2 "$rc"
expect_grep_fixed 'create+merge origin/NEW collision reports the existing remote branch' "a remote branch named 'foo' already exists" "$CASE/collision.log"
expect_grep_fixed 'create+merge origin/NEW collision names the repo url' "$UP" "$CASE/collision.log"
expect_no_grep 'create+merge origin/NEW collision does not report a missing source' 'was not found' "$CASE/collision.log"
if git -C "$BR" show-ref --verify refs/heads/foo >/dev/null 2>&1; then
    fail 'create+merge origin/NEW collision creates no new branch'
else
    pass 'create+merge origin/NEW collision creates no new branch'
fi
expect_eq 'create+merge origin/NEW collision does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge origin/NEW collision'

# --- origin/NEW-NAME with no remote NEW: exit 4 "not found", not self-merge ---
new_case create-merge-origin-missing
up_before=$(upstream_refs)
run_l --create-branch foo --from 2022 --merge origin/foo >"$CASE/origin-missing.log" 2>&1
rc=$?
OUT="$CASE/origin-missing.log"
expect_eq 'create+merge origin/NEW with no remote NEW exits 4' 4 "$rc"
expect_grep_fixed 'create+merge origin/NEW missing reports the missing source' "branch 'foo' was not found" "$CASE/origin-missing.log"
expect_grep_fixed 'create+merge origin/NEW missing says the new branch was not created' "New local branch 'foo' was not created." "$CASE/origin-missing.log"
expect_no_grep 'create+merge origin/NEW missing is not rejected as a self-merge' 'into itself' "$CASE/origin-missing.log"
if git -C "$BR" show-ref --verify refs/heads/foo >/dev/null 2>&1; then
    fail 'create+merge origin/NEW missing creates no new branch'
else
    pass 'create+merge origin/NEW missing creates no new branch'
fi
expect_eq 'create+merge origin/NEW missing does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge origin/NEW missing'

# --- lock busy: exit 75, no new branch ---------------------------------------
new_case create-merge-lock
expect_ok 'fixture: create-merge-lock loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'lock content'
refs_before=$(branch_refs)
exec 8>"${BR}.lock"
if flock -n 8; then
    run_l --create-branch locked --from 2022 --merge loc >"$CASE/lock.log" 2>&1
    rc=$?
    OUT="$CASE/lock.log"
    expect_eq 'create+merge exits 75 while the branch-repository lock is held' 75 "$rc"
    expect_grep_i 'create+merge busy-lock output explains the lock' 'lock|another local branch operation' "$CASE/lock.log"
    if git -C "$BR" show-ref --verify refs/heads/locked >/dev/null 2>&1; then
        fail 'create+merge busy-lock creates no new branch'
    else
        pass 'create+merge busy-lock creates no new branch'
    fi
    expect_eq 'create+merge busy-lock changes no branch-repo refs' "$refs_before" "$(branch_refs)"
    expect_merge_clean 'create+merge busy-lock refusal'
else
    fail 'fixture: could not hold the branch-repository lock for create+merge'
fi
exec 8>&-

# --- missing identity: exit 4, no branch (even for up-to-date merges) --------
new_case create-merge-identity
expect_ok 'fixture: create-merge-identity loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'identity content'
refs_before=$(branch_refs)
up_before=$(upstream_refs)
EXTRA_ENV=(
    GIT_AUTHOR_NAME=
    GIT_AUTHOR_EMAIL=
    GIT_COMMITTER_NAME=
    GIT_COMMITTER_EMAIL=
    GIT_CONFIG_NOSYSTEM=1
    GIT_CONFIG_GLOBAL=/dev/null
)
run_l --create-branch feats --from 2022 --merge loc >"$CASE/identity.log" 2>&1
rc=$?
OUT="$CASE/identity.log"
expect_eq 'create+merge without a git identity exits 4' 4 "$rc"
expect_grep_i 'create+merge missing-identity failure explains the identity' 'identity|user\.name|user\.email' "$CASE/identity.log"
if git -C "$BR" show-ref --verify refs/heads/feats >/dev/null 2>&1; then
    fail 'create+merge missing-identity failure creates no new branch'
else
    pass 'create+merge missing-identity failure creates no new branch'
fi
expect_eq 'create+merge missing-identity failure changes no refs' "$refs_before" "$(branch_refs)"
expect_eq 'create+merge missing-identity failure does not write to origin' "$up_before" "$(upstream_refs)"
expect_merge_clean 'create+merge missing-identity failure'

run_l --create-branch feats2 --from 2022 --merge 2022 >"$CASE/identity-uptodate.log" 2>&1
rc=$?
OUT="$CASE/identity-uptodate.log"
expect_eq 'create+merge all-up-to-date still requires a git identity (exit 4)' 4 "$rc"
expect_grep_i 'create+merge all-up-to-date identity failure explains the identity' 'identity|user\.name|user\.email' "$CASE/identity-uptodate.log"
if git -C "$BR" show-ref --verify refs/heads/feats2 >/dev/null 2>&1; then
    fail 'create+merge all-up-to-date identity failure creates no new branch'
else
    pass 'create+merge all-up-to-date identity failure creates no new branch'
fi
expect_eq 'create+merge all-up-to-date identity failure changes no refs' "$refs_before" "$(branch_refs)"

# plain create (no --merge) still needs no git identity
run_l --create-branch noident --from 2022 >"$CASE/noident.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/noident.log"
expect_eq 'plain --create-branch (no --merge) needs no git identity' 0 "$rc"
expect_eq 'plain --create-branch created the branch without an identity' "$(upstream_tip 2022)" "$(branch_tip noident)"
expect_merge_clean 'plain create without identity'

# --- no --merge: output remains exactly the two v0.0027 lines ---------------
new_case create-plain-exact
base_tip=$(upstream_tip 2022)
run_l --create-branch plain --from 2022 >"$CASE/plain.log" 2>&1
rc=$?
OUT="$CASE/plain.log"
expect_eq 'plain --create-branch still exits 0' 0 "$rc"
expected_plain="[m2tw] created local branch 'plain' at ${base_tip:0:12} (base: remote 2022 @ ${base_tip:0:8})
[m2tw] local only: nothing was pushed. Build it with: m2tw-latest-build --branch 'plain'"
expect_eq 'plain --create-branch output is exactly the two v0.0027 lines' "$expected_plain" "$(cat "$CASE/plain.log")"

# ===========================================================================
# 4d. v0.0029 remote operations: --push-branch / --merge-remote / --create --push
# ===========================================================================
printf '\n--- remote operations: --push-branch ---\n'

# --- push-branch: create remote, up-to-date, fast-forward, no-force refspec --
new_remote_case push-branch-basic
expect_ok 'fixture: push-branch local loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content' 'loc commit'
loc_tip=$(branch_tip loc)
refs_before=$(branch_refs)
remote_before=$(remote_refs)
PUSH_LOG="$CASE/pushes.log"
: >"$PUSH_LOG"
GITDIR=$(make_push_logger "$PUSH_LOG")
if [ -n "$GITDIR" ]; then
    pass 'fixture: push logger installed'
else
    fail 'fixture: push logger installed'
fi
EXTRA_ENV=(PATH="$GITDIR:$PATH")
run_l --push-branch loc >"$CASE/push-create.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/push-create.log"
expect_eq '--push-branch creates a missing remote branch (exit 0)' 0 "$rc"
expect_grep_fixed 'push-branch create prints the created-remote line' "created remote branch 'loc' at ${loc_tip:0:12} (pushed local branch 'loc')" "$CASE/push-create.log"
expect_eq 'push-branch create sets the remote branch to the local tip' "$loc_tip" "$(remote_tip loc)"
expect_eq 'push-branch create leaves other remote refs unchanged' "$remote_before" "$(remote_refs_except loc)"
expect_eq 'push-branch create leaves the local branch tip unchanged' "$loc_tip" "$(branch_tip loc)"
expect_eq 'push-branch create changes no local branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'push-branch create makes exactly one push invocation' 1 "$(wc -l <"$PUSH_LOG" 2>/dev/null || echo 0)"
expect_grep_fixed 'push-branch push targets refs/heads/loc:refs/heads/loc' 'refs/heads/loc:refs/heads/loc' "$PUSH_LOG"
expect_grep_fixed 'push-branch pushes to M2TW_REPO_URL' "push $REMOTE_BARE " "$PUSH_LOG"
expect_no_grep 'push-branch push has no --force/--force-with-lease' 'force' "$PUSH_LOG"
expect_no_grep 'push-branch push refspec has no + (no forced update)' '\+refs/heads' "$PUSH_LOG"
expect_eq 'push-branch sets GIT_TERMINAL_PROMPT=0 for the push' 1 "$(grep -cx '0' "${PUSH_LOG}.env" 2>/dev/null || true)"
remote_after_create=$(remote_refs)

# remote == local: success, no push
: >"$PUSH_LOG"
EXTRA_ENV=(PATH="$GITDIR:$PATH")
run_l --push-branch loc >"$CASE/push-uptodate.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/push-uptodate.log"
expect_eq '--push-branch when remote == local exits 0' 0 "$rc"
expect_grep_fixed 'push-branch up-to-date prints the already-up-to-date line' "remote branch 'loc' is already up to date at ${loc_tip:0:12}" "$CASE/push-uptodate.log"
expect_eq 'push-branch up-to-date performs no push' 0 "$(wc -l <"$PUSH_LOG" 2>/dev/null || echo 0)"
expect_eq 'push-branch up-to-date leaves the remote unchanged' "$remote_after_create" "$(remote_refs)"

# local ahead (remote tip is an ancestor): fast-forward push
add_local_commit loc loc2.txt 'loc content 2' 'loc commit 2'
loc_tip2=$(branch_tip loc)
: >"$PUSH_LOG"
EXTRA_ENV=(PATH="$GITDIR:$PATH")
run_l --push-branch loc >"$CASE/push-update.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/push-update.log"
expect_eq '--push-branch fast-forward update exits 0' 0 "$rc"
expect_grep_fixed 'push-branch update prints old -> new' "pushed local branch 'loc' to remote: ${loc_tip:0:12} -> ${loc_tip2:0:12}" "$CASE/push-update.log"
expect_eq 'push-branch update moves the remote branch to the new local tip' "$loc_tip2" "$(remote_tip loc)"
expect_eq 'push-branch update leaves other remote refs unchanged' "$remote_before" "$(remote_refs_except loc)"
expect_eq 'push-branch update leaves the local tip unchanged' "$loc_tip2" "$(branch_tip loc)"
expect_eq 'push-branch update makes exactly one push invocation' 1 "$(wc -l <"$PUSH_LOG" 2>/dev/null || echo 0)"
expect_grep_fixed 'push-branch update push targets refs/heads/loc:refs/heads/loc' 'refs/heads/loc:refs/heads/loc' "$PUSH_LOG"
expect_no_grep 'push-branch update push has no force' 'force' "$PUSH_LOG"
expect_no_grep 'push-branch update push refspec has no +' '\+refs/heads' "$PUSH_LOG"
expect_eq 'push-branch leaves the local branch without upstream tracking' '' "$(git -C "$BR" config --get branch.loc.remote 2>/dev/null || true)"
expect_merge_clean 'push-branch operations'

# --- push-branch: local behind / diverged refusal, nothing pushed -----------
new_remote_case push-branch-diverged
expect_ok 'fixture: push-branch-diverged loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content' 'loc commit'
expect_ok 'fixture: push-branch-diverged initial push' run_l --push-branch loc
add_remote_commit loc remote-only.txt 'remote only' 'remote only commit'
remote_after_remote_commit=$(remote_refs)
local_behind=$(branch_tip loc)
run_l --push-branch loc >"$CASE/behind.log" 2>&1
rc=$?
OUT="$CASE/behind.log"
expect_eq '--push-branch refuses when the local branch is behind the remote (exit 4)' 4 "$rc"
expect_grep_fixed 'push-branch behind refusal says the remote has commits not in the local branch' "remote branch 'loc' has commits that are not in the local branch (or has diverged); nothing was pushed" "$CASE/behind.log"
expect_grep_fixed 'push-branch behind refusal hints to merge the remote first' 'Merge the remote branch into the local branch first' "$CASE/behind.log"
expect_grep_fixed 'push-branch behind refusal says no force-push' 'No force-push is ever performed.' "$CASE/behind.log"
expect_eq 'push-branch behind refusal leaves the remote unchanged' "$remote_after_remote_commit" "$(remote_refs)"
expect_eq 'push-branch behind refusal leaves the local tip unchanged' "$local_behind" "$(branch_tip loc)"

add_local_commit loc local-only.txt 'local only' 'local only commit'
local_diverged=$(branch_tip loc)
run_l --push-branch loc >"$CASE/diverged.log" 2>&1
rc=$?
OUT="$CASE/diverged.log"
expect_eq '--push-branch refuses a diverged local branch (exit 4)' 4 "$rc"
expect_grep_fixed 'push-branch diverged refusal says nothing was pushed' "remote branch 'loc' has commits that are not in the local branch (or has diverged); nothing was pushed" "$CASE/diverged.log"
expect_eq 'push-branch diverged refusal leaves the remote unchanged' "$remote_after_remote_commit" "$(remote_refs)"
expect_eq 'push-branch diverged refusal leaves the local tip unchanged' "$local_diverged" "$(branch_tip loc)"
expect_merge_clean 'push-branch refusals'

# --- push-branch: rejected push and unreachable remote ----------------------
new_remote_case push-branch-reject
expect_ok 'fixture: push-branch-reject loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content' 'loc commit'
loc_tip=$(branch_tip loc)
remote_before=$(remote_refs)
if reject_all_pushes; then
    pass 'fixture: remote update hook installed to reject the push'
else
    fail 'fixture: remote update hook installed to reject the push'
fi
run_l --push-branch loc >"$CASE/push-reject.log" 2>&1
rc=$?
OUT="$CASE/push-reject.log"
expect_eq '--push-branch with a rejected push exits 4' 4 "$rc"
expect_grep_fixed 'push rejection says the remote branch was not changed' "pushing local branch 'loc' failed; the remote branch was not changed" "$CASE/push-reject.log"
expect_grep 'push rejection shows git output hints' 'git said:' "$CASE/push-reject.log"
expect_grep 'push rejection shows the remote/hook rejection' 'hook declined|remote rejected|failed to push' "$CASE/push-reject.log"
expect_eq 'push rejection leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_eq 'push rejection creates no remote loc branch' '' "$(remote_tip loc)"
expect_eq 'push rejection leaves the local tip unchanged' "$loc_tip" "$(branch_tip loc)"
clear_push_hook
expect_merge_clean 'push-branch rejection'

REPO_URL="$CASE/no-such-remote"
run_l --push-branch loc >"$CASE/push-network.log" 2>&1
rc=$?
OUT="$CASE/push-network.log"
expect_eq '--push-branch with an unreachable remote exits 4' 4 "$rc"
expect_grep_fixed 'push-branch unreachable remote reports the query failure' "cannot query the remote repository for branch 'loc'" "$CASE/push-network.log"
expect_grep_fixed 'push-branch unreachable remote says nothing was pushed' 'Nothing was pushed; the remote branch was not changed.' "$CASE/push-network.log"
expect_grep_fixed 'push-branch unreachable remote hints at the network/login' 'Check the network connection and the GitHub login' "$CASE/push-network.log"
expect_eq 'push-branch unreachable remote leaves the local tip unchanged' "$loc_tip" "$(branch_tip loc)"

# --- push-branch: missing local branch and invalid name ---------------------
new_remote_case push-branch-missing-local
remote_before=$(remote_refs)
run_l --push-branch nope >"$CASE/push-missing.log" 2>&1
rc=$?
OUT="$CASE/push-missing.log"
expect_eq '--push-branch with a missing local branch exits 2' 2 "$rc"
expect_grep_fixed 'push-branch missing local says the branch does not exist' "local branch 'nope' does not exist in $BR" "$CASE/push-missing.log"
expect_grep_fixed 'push-branch missing local hints at --create-branch' "Create it first: m2tw-latest-build --create-branch 'nope' --from BASE" "$CASE/push-missing.log"
expect_grep_fixed 'push-branch missing local hints at --branch-list' 'List local branches with: m2tw-latest-build --branch-list' "$CASE/push-missing.log"
expect_eq 'push-branch missing local leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_eq 'push-branch missing local creates no local branch' '' "$(branch_tip nope)"

run_l --push-branch 'bad..x' >"$CASE/push-invalid.log" 2>&1
rc=$?
OUT="$CASE/push-invalid.log"
expect_eq '--push-branch with an invalid name exits 2' 2 "$rc"
expect_grep_fixed 'push-branch invalid name is refused as an invalid branch name' 'invalid branch name: bad..x' "$CASE/push-invalid.log"
expect_eq 'push-branch invalid name leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'push-branch missing local / invalid name'

# --- lock busy: push-branch, create --push and merge-remote all exit 75 -----
new_remote_case remote-operations-lock
expect_ok 'fixture: remote-lock local loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content'
loc_tip=$(branch_tip loc)
remote_before=$(remote_refs)
exec 8>"${BR}.lock"
if flock -n 8; then
    run_l --push-branch loc >"$CASE/push-lock.log" 2>&1
    rc=$?
    OUT="$CASE/push-lock.log"
    expect_eq '--push-branch exits 75 while the branch-repository lock is held' 75 "$rc"
    expect_grep_i 'push-branch busy-lock output explains the lock' 'lock|another local branch operation' "$CASE/push-lock.log"
    expect_eq 'push-branch busy-lock leaves the remote unchanged' "$remote_before" "$(remote_refs)"
    expect_eq 'push-branch busy-lock leaves the local tip unchanged' "$loc_tip" "$(branch_tip loc)"

    run_l --create-branch lockpush --from 2022 --push >"$CASE/create-lock.log" 2>&1
    rc=$?
    OUT="$CASE/create-lock.log"
    expect_eq '--create-branch --push exits 75 while the branch-repository lock is held' 75 "$rc"
    expect_grep_i 'create --push busy-lock output explains the lock' 'lock|another local branch operation' "$CASE/create-lock.log"
    expect_eq 'create --push busy-lock creates no local branch' '' "$(branch_tip lockpush)"
    expect_eq 'create --push busy-lock leaves the remote unchanged' "$remote_before" "$(remote_refs)"

    run_l --merge-remote 2022 --merge beta >"$CASE/merge-remote-lock.log" 2>&1
    rc=$?
    OUT="$CASE/merge-remote-lock.log"
    expect_eq '--merge-remote exits 75 while the branch-repository lock is held' 75 "$rc"
    expect_grep_i 'merge-remote busy-lock output explains the lock' 'lock|another local branch operation' "$CASE/merge-remote-lock.log"
    expect_eq 'merge-remote busy-lock creates no local target branch' '' "$(branch_tip 2022)"
    expect_eq 'merge-remote busy-lock leaves the remote unchanged' "$remote_before" "$(remote_refs)"
    expect_merge_clean 'remote-operation busy-lock refusals'
else
    fail 'fixture: could not hold the branch-repository lock for remote operations'
fi
exec 8>&-

printf '\n--- remote operations: --create-branch --push ---\n'

# --- create --push: remote branch created; push lines after the create output -
new_remote_case create-push
base_tip=$(remote_tip 2022)
remote_before=$(remote_refs)
run_l --create-branch newb --from 2022 --push >"$CASE/create-push.log" 2>&1
rc=$?
OUT="$CASE/create-push.log"
expect_eq '--create-branch --push exits 0' 0 "$rc"
tip=$(branch_tip newb)
expect_eq 'create --push creates the local branch at the base tip' "$base_tip" "$tip"
expect_eq 'create --push creates the remote branch at the same tip' "$tip" "$(remote_tip newb)"
expect_grep_fixed 'create --push prints the created local line' "created local branch 'newb' at ${base_tip:0:12} (base: remote 2022 @ ${base_tip:0:8})" "$CASE/create-push.log"
expect_grep_fixed 'create --push prints the created remote line' "created remote branch 'newb' at ${tip:0:12} (pushed local branch 'newb')" "$CASE/create-push.log"
expect_eq 'create --push leaves other remote refs unchanged' "$remote_before" "$(remote_refs_except newb)"
expect_eq 'create --push new local branch has no upstream tracking' '' "$(git -C "$BR" config --get branch.newb.remote 2>/dev/null || true)"
local_line=$(grep -nF "created local branch 'newb'" "$CASE/create-push.log" | head -n 1 | cut -d: -f1)
remote_line=$(grep -nF "created remote branch 'newb'" "$CASE/create-push.log" | head -n 1 | cut -d: -f1)
if [ -n "$local_line" ] && [ -n "$remote_line" ] && [ "$local_line" -lt "$remote_line" ]; then
    pass 'create --push prints the create output before the push line'
else
    fail 'create --push prints the create output before the push line'
fi
expect_merge_clean 'create --push clean'

# create + merge + push: local merge first, then the remote branch is created
expect_ok 'fixture: create-push local loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content' 'loc commit'
loc_tip=$(branch_tip loc)
remote_after_newb=$(remote_refs)
run_l --create-branch newb2 --from 2022 --merge loc --push >"$CASE/create-merge-push.log" 2>&1
rc=$?
OUT="$CASE/create-merge-push.log"
expect_eq 'create+merge+push exits 0' 0 "$rc"
tip2=$(branch_tip newb2)
expect_eq 'create+merge+push local branch is at the merged tip' "$loc_tip" "$tip2"
expect_eq 'create+merge+push remote branch is at the merged tip' "$tip2" "$(remote_tip newb2)"
expect_grep_fixed 'create+merge+push prints the merged source line' "source 'loc': merged" "$CASE/create-merge-push.log"
expect_grep_fixed 'create+merge+push prints the created remote line' "created remote branch 'newb2' at ${tip2:0:12} (pushed local branch 'newb2')" "$CASE/create-merge-push.log"
expect_eq 'create+merge+push leaves other remote refs unchanged' "$remote_after_newb" "$(remote_refs_except newb2)"
local_line=$(grep -nF "created local branch 'newb2'" "$CASE/create-merge-push.log" | head -n 1 | cut -d: -f1)
source_line=$(grep -nF "source 'loc': merged" "$CASE/create-merge-push.log" | head -n 1 | cut -d: -f1)
remote_line=$(grep -nF "created remote branch 'newb2'" "$CASE/create-merge-push.log" | head -n 1 | cut -d: -f1)
if [ -n "$local_line" ] && [ -n "$source_line" ] && [ -n "$remote_line" ] \
        && [ "$local_line" -lt "$source_line" ] && [ "$source_line" -lt "$remote_line" ]; then
    pass 'create+merge+push prints create, merge and push output in order'
else
    fail 'create+merge+push prints create, merge and push output in order'
fi
expect_merge_clean 'create+merge+push clean'

# no --push: unchanged v0.0028 behaviour, no remote branch / remote write
remote_before_nopush=$(remote_refs)
run_l --create-branch localonly --from 2022 >"$CASE/create-nopush.log" 2>&1
rc=$?
OUT="$CASE/create-nopush.log"
expect_eq '--create-branch without --push still exits 0' 0 "$rc"
expect_eq '--create-branch without --push creates the local branch' "$base_tip" "$(branch_tip localonly)"
expect_eq '--create-branch without --push creates no remote branch' '' "$(remote_tip localonly)"
expect_eq '--create-branch without --push leaves the remote unchanged' "$remote_before_nopush" "$(remote_refs)"
expected_nopush="[m2tw] created local branch 'localonly' at ${base_tip:0:12} (base: remote 2022 @ ${base_tip:0:8})
[m2tw] local only: nothing was pushed. Build it with: m2tw-latest-build --branch 'localonly'"
expect_eq '--create-branch without --push output is still exactly the two v0.0028 lines' "$expected_nopush" "$(cat "$CASE/create-nopush.log")"

# the v0.0027 remote-name collision rule still applies with --push
remote_before_collision=$(remote_refs)
run_l --create-branch beta --from 2022 --push >"$CASE/create-push-collision.log" 2>&1
rc=$?
OUT="$CASE/create-push-collision.log"
expect_eq 'create --push with an existing remote name still fails with the collision (exit 2)' 2 "$rc"
expect_grep_fixed 'create --push collision reports the existing remote branch' "a remote branch named 'beta' already exists" "$CASE/create-push-collision.log"
expect_eq 'create --push collision creates no local branch' '' "$(branch_tip beta)"
expect_eq 'create --push collision leaves the remote unchanged' "$remote_before_collision" "$(remote_refs)"

# --- create --push with a rejected push: the local branch is kept ------------
new_remote_case create-push-failure
base_tip=$(remote_tip 2022)
remote_before=$(remote_refs)
if reject_all_pushes; then
    pass 'fixture: remote update hook installed to reject create --push'
else
    fail 'fixture: remote update hook installed to reject create --push'
fi
run_l --create-branch newfail --from 2022 --push >"$CASE/create-push-fail.log" 2>&1
rc=$?
OUT="$CASE/create-push-fail.log"
expect_eq 'create --push with a rejected push exits 4' 4 "$rc"
expect_grep_fixed 'create --push failure prints the created local line first' "created local branch 'newfail' at ${base_tip:0:12}" "$CASE/create-push-fail.log"
expect_grep_fixed 'create --push failure says the local branch was created but the push failed' "local branch 'newfail' was created locally, but the push failed; the remote branch was not changed" "$CASE/create-push-fail.log"
expect_grep_fixed 'create --push failure says the local branch was kept' "The local branch 'newfail' was kept; upload it with: m2tw-latest-build --push-branch 'newfail'" "$CASE/create-push-fail.log"
expect_grep 'create --push failure shows git output hints' 'git said:' "$CASE/create-push-fail.log"
expect_eq 'create --push failure keeps the local branch' "$base_tip" "$(branch_tip newfail)"
expect_eq 'create --push failure creates no remote branch' '' "$(remote_tip newfail)"
expect_eq 'create --push failure leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_eq 'create --push failure keeps no upstream tracking on the kept branch' '' "$(git -C "$BR" config --get branch.newfail.remote 2>/dev/null || true)"
expect_merge_clean 'create --push failure'

# create + merge + push failure: the merged local branch is kept, remote unchanged
expect_ok 'fixture: create-push-failure loc' run_l --create-branch loc --from 2022
add_local_commit loc loc.txt 'loc content'
loc_tip=$(branch_tip loc)
remote_before2=$(remote_refs)
run_l --create-branch failm --from 2022 --merge loc --push >"$CASE/create-merge-push-fail.log" 2>&1
rc=$?
OUT="$CASE/create-merge-push-fail.log"
expect_eq 'create+merge+push with a rejected push exits 4' 4 "$rc"
expect_grep_fixed 'create+merge+push failure prints the merged source line' "source 'loc': merged" "$CASE/create-merge-push-fail.log"
expect_grep_fixed 'create+merge+push failure prints the new merged tip' "new tip: ${loc_tip:0:12}" "$CASE/create-merge-push-fail.log"
expect_grep_fixed 'create+merge+push failure says the push failed and the remote was not changed' "local branch 'failm' was created locally, but the push failed; the remote branch was not changed" "$CASE/create-merge-push-fail.log"
expect_grep_fixed 'create+merge+push failure says the local branch was kept' "The local branch 'failm' was kept; upload it with: m2tw-latest-build --push-branch 'failm'" "$CASE/create-merge-push-fail.log"
expect_eq 'create+merge+push failure keeps the local branch at the merged tip' "$loc_tip" "$(branch_tip failm)"
expect_eq 'create+merge+push failure creates no remote branch' '' "$(remote_tip failm)"
expect_eq 'create+merge+push failure leaves the remote unchanged' "$remote_before2" "$(remote_refs)"
expect_merge_clean 'create+merge+push failure'
clear_push_hook

printf '\n--- remote operations: --merge-remote ---\n'

# Semantics pinned by the cases below: a plain --merge name always means the
# REMOTE branch even when a local branch of the same name exists; origin/TARGET
# is stripped to TARGET for local-target handling and for the self-source
# refusal (origin/T == T); and the local target is only created / fast-forwarded
# after the target+sources are fetched and the git-identity check has passed, so
# a missing identity leaves an absent local target absent and an existing one
# untouched.  Push rejection is simulated with the bare remote's update hook.

# --- clean multi-source remote merge: local target created, only target pushed
new_remote_case merge-remote-clean
# a local branch with the source name exists (ahead of the remote); a plain
# --merge name must still mean the REMOTE branch
expect_ok 'fixture: merge-remote-clean local s1' run_l --create-branch s1 --from 2022
add_local_commit s1 local-s1.txt 'local s1 content' 'local s1 commit'
local_s1_tip=$(branch_tip s1)
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
add_remote_branch s2 2022 s2.txt 's2 content' 's2 commit'
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
tgt_tip=$(remote_tip tgt)
s1_tip=$(remote_tip s1)
s2_tip=$(remote_tip s2)
others_before=$(remote_refs_except tgt)
PUSH_LOG="$CASE/pushes.log"
: >"$PUSH_LOG"
GITDIR=$(make_push_logger "$PUSH_LOG")
EXTRA_ENV=(PATH="$GITDIR:$PATH")
run_l --merge-remote origin/tgt --merge origin/s1 --merge s2 >"$CASE/merge-clean.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/merge-clean.log"
expect_eq '--merge-remote clean multi-source merge exits 0' 0 "$rc"
new_tip=$(remote_tip tgt)
expect_eq 'merge-remote local target is at the merged remote tip' "$new_tip" "$(branch_tip tgt)"
if [ -n "$new_tip" ] && [ "$new_tip" != "$tgt_tip" ]; then
    pass 'merge-remote updated the remote target'
else
    fail 'merge-remote updated the remote target'
fi
expect_eq 'merge-remote remote target has the remote s1 content' 's1 content' "$(git -C "$REMOTE_BARE" show tgt:s1.txt 2>/dev/null)"
expect_eq 'merge-remote remote target has the s2 content' 's2 content' "$(git -C "$REMOTE_BARE" show tgt:s2.txt 2>/dev/null)"
expect_eq 'merge-remote remote target keeps its own content' 'tgt content' "$(git -C "$REMOTE_BARE" show tgt:tgt.txt 2>/dev/null)"
if git -C "$REMOTE_BARE" cat-file -e tgt:local-s1.txt 2>/dev/null; then
    fail 'merge-remote plain source name uses the REMOTE branch, not the same-named local one'
else
    pass 'merge-remote plain source name uses the REMOTE branch, not the same-named local one'
fi
expect_eq 'merge-remote leaves the same-named local source branch unchanged' "$local_s1_tip" "$(branch_tip s1)"
expect_ancestor 'merge-remote local target contains the remote s1 tip' "$s1_tip" tgt
expect_ancestor 'merge-remote local target contains the remote s2 tip' "$s2_tip" tgt
git -C "$REMOTE_BARE" log --format='%s' tgt >"$CASE/remote-log.txt" 2>/dev/null
expect_grep 'merge-remote commit message names s1 and the target' "Merge branch 's1' into tgt" "$CASE/remote-log.txt"
expect_grep 'merge-remote commit message names s2 and the target' "Merge branch 's2' into tgt" "$CASE/remote-log.txt"
expect_grep_fixed 'merge-remote clean prints source s1 line' "source 's1': merged" "$CASE/merge-clean.log"
expect_grep_fixed 'merge-remote clean prints source s2 line' "source 's2': merged" "$CASE/merge-clean.log"
expect_grep_fixed 'merge-remote clean summary' "merged 2 source(s) into remote branch 'tgt' (0 already up to date)" "$CASE/merge-clean.log"
expect_grep_fixed 'merge-remote clean merged detail in CLI order' '  merged: s1 s2' "$CASE/merge-clean.log"
expect_grep_fixed 'merge-remote clean updated line' "remote branch 'tgt' updated: ${tgt_tip:0:12} -> ${new_tip:0:12}" "$CASE/merge-clean.log"
expect_grep_fixed 'merge-remote clean local target line' "local branch 'tgt' now at ${new_tip:0:12}" "$CASE/merge-clean.log"
expect_grep_fixed 'merge-remote clean final line says only the target was pushed' "only remote branch 'tgt' was pushed (nothing else was changed)." "$CASE/merge-clean.log"
expect_eq 'merge-remote clean leaves non-target remote refs unchanged' "$others_before" "$(remote_refs_except tgt)"
expect_eq 'merge-remote clean makes exactly one push call' 1 "$(wc -l <"$PUSH_LOG" 2>/dev/null || echo 0)"
expect_grep_fixed 'merge-remote push targets only refs/heads/tgt' 'refs/heads/tgt:refs/heads/tgt' "$PUSH_LOG"
expect_grep_fixed 'merge-remote pushes to M2TW_REPO_URL' "push $REMOTE_BARE " "$PUSH_LOG"
expect_no_grep 'merge-remote push has no --force/--force-with-lease' 'force' "$PUSH_LOG"
expect_no_grep 'merge-remote push refspec has no + (no forced update)' '\+refs/heads' "$PUSH_LOG"
expect_eq 'merge-remote sets GIT_TERMINAL_PROMPT=0 for the push' 1 "$(grep -cx '0' "${PUSH_LOG}.env" 2>/dev/null || true)"
expect_no_grep 'merge-remote push does not include the source s1' 'refs/heads/s1' "$PUSH_LOG"
expect_no_grep 'merge-remote push does not include the source s2' 'refs/heads/s2' "$PUSH_LOG"
expect_no_grep 'merge-remote push does not include the local base branch' 'refs/heads/2022' "$PUSH_LOG"
expect_eq 'merge-remote-created local target has no upstream tracking' '' "$(git -C "$BR" config --get branch.tgt.remote 2>/dev/null || true)"
expect_merge_clean 'merge-remote clean'

# --- remote fast-forward merge: source descends from the target -------------
new_remote_case merge-remote-ff
old_2022=$(remote_tip 2022)
beta_tip=$(remote_tip beta)
others_before=$(remote_refs_except 2022)
run_l --merge-remote 2022 --merge origin/beta >"$CASE/merge-ff.log" 2>&1
rc=$?
OUT="$CASE/merge-ff.log"
expect_eq 'merge-remote fast-forward exits 0' 0 "$rc"
expect_eq 'merge-remote fast-forward moves the remote target to the source tip' "$beta_tip" "$(remote_tip 2022)"
expect_eq 'merge-remote fast-forward leaves the local target at the same tip' "$beta_tip" "$(branch_tip 2022)"
expect_eq 'merge-remote fast-forward remote target has the source content' 'beta content' "$(git -C "$REMOTE_BARE" show 2022:beta.txt 2>/dev/null)"
expect_eq 'merge-remote fast-forward records no merge commit' 0 "$(git -C "$REMOTE_BARE" rev-list --merges --count 2022 2>/dev/null || echo 0)"
expect_grep_fixed 'merge-remote fast-forward prints the source line' "source 'beta': merged" "$CASE/merge-ff.log"
expect_grep_fixed 'merge-remote fast-forward summary' "merged 1 source(s) into remote branch '2022' (0 already up to date)" "$CASE/merge-ff.log"
expect_grep_fixed 'merge-remote fast-forward updated line' "remote branch '2022' updated: ${old_2022:0:12} -> ${beta_tip:0:12}" "$CASE/merge-ff.log"
expect_grep_fixed 'merge-remote fast-forward local target line' "local branch '2022' now at ${beta_tip:0:12}" "$CASE/merge-ff.log"
expect_grep_fixed 'merge-remote fast-forward final only-target line' "only remote branch '2022' was pushed (nothing else was changed)." "$CASE/merge-ff.log"
expect_eq 'merge-remote fast-forward leaves non-target remote refs unchanged' "$others_before" "$(remote_refs_except 2022)"
expect_eq 'merge-remote-created local 2022 has no upstream tracking' '' "$(git -C "$BR" config --get branch.2022.remote 2>/dev/null || true)"
expect_merge_clean 'merge-remote fast-forward'

# --- all sources already up to date: remote unchanged, local target created --
new_remote_case merge-remote-uptodate
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
tgt_tip=$(remote_tip tgt)
remote_before=$(remote_refs)
run_l --merge-remote tgt --merge 2022 --merge 2022 >"$CASE/merge-uptodate.log" 2>&1
rc=$?
OUT="$CASE/merge-uptodate.log"
expect_eq 'merge-remote with only up-to-date sources exits 0' 0 "$rc"
expect_eq 'merge-remote up-to-date leaves the remote target tip unchanged' "$tgt_tip" "$(remote_tip tgt)"
expect_eq 'merge-remote up-to-date keeps the local target at the remote tip' "$tgt_tip" "$(branch_tip tgt)"
expect_grep_fixed 'merge-remote up-to-date prints the source line' "source '2022': already up to date" "$CASE/merge-uptodate.log"
expect_eq 'merge-remote identical remote source names are deduplicated to one source line' 1 "$(grep -cF "source '2022':" "$CASE/merge-uptodate.log" 2>/dev/null || true)"
expect_grep_fixed 'merge-remote up-to-date summary' "merged 0 source(s) into remote branch 'tgt' (1 already up to date)" "$CASE/merge-uptodate.log"
expect_grep_fixed 'merge-remote up-to-date detail line' '  already up to date: 2022' "$CASE/merge-uptodate.log"
expect_no_grep 'merge-remote up-to-date omits the empty merged detail line' 'merged: ' "$CASE/merge-uptodate.log"
expect_grep_fixed 'merge-remote up-to-date line' "remote branch 'tgt' is already up to date at ${tgt_tip:0:12}" "$CASE/merge-uptodate.log"
expect_grep_fixed 'merge-remote up-to-date local target line' "local branch 'tgt' now at ${tgt_tip:0:12}" "$CASE/merge-uptodate.log"
expect_grep_fixed 'merge-remote up-to-date final only-target line' "only remote branch 'tgt' was pushed (nothing else was changed)." "$CASE/merge-uptodate.log"
expect_eq 'merge-remote up-to-date leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote up-to-date'

# --- local target behind the remote is fast-forwarded to the remote first ----
new_remote_case merge-remote-local-behind
expect_ok 'fixture: create local tgt before the remote tgt exists' run_l --create-branch tgt --from 2022
local_tgt_old=$(branch_tip tgt)
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
tgt_remote=$(remote_tip tgt)
others_before=$(remote_refs_except tgt)
run_l --merge-remote tgt --merge s1 >"$CASE/merge-behind.log" 2>&1
rc=$?
OUT="$CASE/merge-behind.log"
expect_eq 'merge-remote with a local target behind the remote exits 0' 0 "$rc"
new_tip=$(remote_tip tgt)
expect_eq 'merge-remote local target ends at the merged remote tip' "$new_tip" "$(branch_tip tgt)"
expect_eq 'merge-remote local target contains the remote target content' 'tgt content' "$(git -C "$BR" show tgt:tgt.txt 2>/dev/null)"
expect_eq 'merge-remote local target contains the merged source content' 's1 content' "$(git -C "$BR" show tgt:s1.txt 2>/dev/null)"
expect_grep_fixed 'merge-remote local-behind prints the source line' "source 's1': merged" "$CASE/merge-behind.log"
expect_grep_fixed 'merge-remote local-behind updated line' "remote branch 'tgt' updated: ${tgt_remote:0:12} -> ${new_tip:0:12}" "$CASE/merge-behind.log"
expect_grep_fixed 'merge-remote local-behind local target line' "local branch 'tgt' now at ${new_tip:0:12}" "$CASE/merge-behind.log"
expect_eq 'merge-remote local-behind leaves non-target remote refs unchanged' "$others_before" "$(remote_refs_except tgt)"
if [ "$local_tgt_old" != "$new_tip" ]; then
    pass 'merge-remote local-behind advanced the local target from its old tip'
else
    fail 'merge-remote local-behind advanced the local target from its old tip'
fi
expect_merge_clean 'merge-remote local behind'

# --- local target ahead/diverged: refused (exit 2), nothing changed ----------
new_remote_case merge-remote-local-ahead
expect_ok 'fixture: merge-remote-local-ahead local tgt' run_l --create-branch tgt --from 2022
add_local_commit tgt local-only.txt 'local only content' 'local only commit'
local_tgt_tip=$(branch_tip tgt)
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
remote_before=$(remote_refs)
run_l --merge-remote tgt --merge s1 >"$CASE/merge-ahead.log" 2>&1
rc=$?
OUT="$CASE/merge-ahead.log"
expect_eq 'merge-remote with a diverged local target is refused (exit 2)' 2 "$rc"
expect_grep_fixed 'merge-remote local-ahead says the local branch has commits not on the remote' "local branch 'tgt' has commits that are not on the remote branch 'tgt' (or has diverged); nothing was changed" "$CASE/merge-ahead.log"
expect_grep_fixed 'merge-remote local-ahead hints at --push-branch' "Upload it first: m2tw-latest-build --push-branch 'tgt'" "$CASE/merge-ahead.log"
expect_grep_fixed 'merge-remote local-ahead hints at moving/deleting the local branch' 'Or move/delete the local branch, then merge the remote branches again.' "$CASE/merge-ahead.log"
expect_grep_fixed 'merge-remote local-ahead says it never force-pushes' 'The remote merge uses the remote branch as its base; it never force-pushes.' "$CASE/merge-ahead.log"
expect_no_grep 'merge-remote local-ahead does not merge any source' "source 's1'" "$CASE/merge-ahead.log"
expect_eq 'merge-remote local-ahead leaves the local target tip unchanged' "$local_tgt_tip" "$(branch_tip tgt)"
expect_eq 'merge-remote local-ahead leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote local ahead refusal'

# --- local target checked out in a user worktree: refused; succeeds after ----
new_remote_case merge-remote-worktree
expect_ok 'fixture: create local tgt for the worktree guard' run_l --create-branch tgt --from 2022
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
USER_WT="$CASE/user-worktree"
if git -C "$BR" worktree add --quiet "$USER_WT" tgt >"$OUT" 2>&1 \
        && [ "$(git -C "$USER_WT" rev-parse --abbrev-ref HEAD 2>/dev/null)" = tgt ]; then
    pass 'fixture: user worktree on local tgt for merge-remote'
else
    fail 'fixture: user worktree on local tgt for merge-remote'
fi
remote_before=$(remote_refs)
local_tgt_tip=$(branch_tip tgt)
run_l --merge-remote tgt --merge s1 >"$CASE/merge-worktree.log" 2>&1
rc=$?
OUT="$CASE/merge-worktree.log"
expect_eq 'merge-remote with the local target in a user worktree is refused (exit 2)' 2 "$rc"
expect_grep_fixed 'merge-remote worktree guard names the user worktree' "local branch 'tgt' is checked out in another worktree: $USER_WT" "$CASE/merge-worktree.log"
expect_eq 'merge-remote worktree guard leaves the local target tip unchanged' "$local_tgt_tip" "$(branch_tip tgt)"
expect_eq 'merge-remote worktree guard leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_eq 'merge-remote worktree guard leaves the user worktree at its commit' "$local_tgt_tip" "$(git -C "$USER_WT" rev-parse HEAD 2>/dev/null)"
git -C "$BR" worktree list --porcelain >"$CASE/worktrees.txt" 2>/dev/null
expect_grep_fixed 'merge-remote worktree guard keeps the user worktree listed' "worktree $USER_WT" "$CASE/worktrees.txt"
expect_no_merge_temp 'merge-remote worktree guard leaves no .m2tw-merge.* temp dir'
expect_no_file 'merge-remote worktree guard leaves no legacy .merge-worktree' "${BR}.merge-worktree"

git -C "$BR" worktree remove "$USER_WT" >"$OUT" 2>&1
run_l --merge-remote tgt --merge s1 >"$CASE/merge-worktree-ok.log" 2>&1
rc=$?
OUT="$CASE/merge-worktree-ok.log"
expect_eq 'merge-remote succeeds after the user worktree is removed' 0 "$rc"
new_tip=$(remote_tip tgt)
expect_eq 'merge-remote after worktree removal leaves the local target at the merged tip' "$new_tip" "$(branch_tip tgt)"
expect_eq 'merge-remote after worktree removal local target has the remote target content' 'tgt content' "$(git -C "$BR" show tgt:tgt.txt 2>/dev/null)"
expect_eq 'merge-remote after worktree removal local target has the source content' 's1 content' "$(git -C "$BR" show tgt:s1.txt 2>/dev/null)"
expect_merge_clean 'merge-remote after worktree removal'

# --- missing remote target: exit 4, nothing changed -------------------------
new_remote_case merge-remote-target-missing
remote_before=$(remote_refs)
run_l --merge-remote no-such-target --merge beta >"$CASE/merge-target-missing.log" 2>&1
rc=$?
OUT="$CASE/merge-target-missing.log"
expect_eq 'merge-remote with a missing remote target exits 4' 4 "$rc"
expect_grep_fixed 'merge-remote missing target reports the branch' "branch 'no-such-target' was not found in $REMOTE_BARE" "$CASE/merge-target-missing.log"
expect_grep_fixed 'merge-remote missing target hints at --branch-list' 'List remote branches with: m2tw-latest-build --branch-list' "$CASE/merge-target-missing.log"
expect_grep_fixed 'merge-remote missing target says the target must exist and nothing changed' 'The remote target branch must already exist; nothing was changed.' "$CASE/merge-target-missing.log"
expect_no_grep 'merge-remote missing target does not resolve/merge a source' "source 'beta'" "$CASE/merge-target-missing.log"
expect_eq 'merge-remote missing target creates no local target' '' "$(branch_tip no-such-target)"
expect_eq 'merge-remote missing target leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote missing target'

# --- missing remote source: exit 4, local target not created, nothing pushed --
new_remote_case merge-remote-source-missing
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
remote_before=$(remote_refs)
run_l --merge-remote tgt --merge s1 --merge no-such-source >"$CASE/merge-source-missing.log" 2>&1
rc=$?
OUT="$CASE/merge-source-missing.log"
expect_eq 'merge-remote with a missing remote source exits 4' 4 "$rc"
expect_grep_fixed 'merge-remote missing source reports the branch' "branch 'no-such-source' was not found in $REMOTE_BARE" "$CASE/merge-source-missing.log"
expect_grep_fixed 'merge-remote missing source hints at --branch-list' 'List remote branches with: m2tw-latest-build --branch-list' "$CASE/merge-source-missing.log"
expect_grep_fixed 'merge-remote missing source says nothing was changed or pushed' 'Nothing was changed; nothing was pushed.' "$CASE/merge-source-missing.log"
expect_no_grep 'merge-remote missing source does not merge the resolvable source' "source 's1'" "$CASE/merge-source-missing.log"
expect_eq 'merge-remote missing source does not create the local target' '' "$(branch_tip tgt)"
expect_eq 'merge-remote missing source leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote missing source'

# --- self-source / no sources: exit 2, no repo or remote change --------------
new_remote_case merge-remote-self
remote_before=$(remote_refs)
run_l --merge-remote tgt --merge tgt >"$CASE/merge-self.log" 2>&1
rc=$?
OUT="$CASE/merge-self.log"
expect_eq 'merge-remote with source == target is refused (exit 2)' 2 "$rc"
expect_grep_fixed 'merge-remote self-source refusal names the remote branch' "cannot merge remote branch 'tgt' into itself" "$CASE/merge-self.log"
expect_no_file 'merge-remote self-source refusal creates no branch repository' "$BR"
expect_no_file 'merge-remote self-source refusal creates no lock' "${BR}.lock"
expect_eq 'merge-remote self-source refusal leaves the remote unchanged' "$remote_before" "$(remote_refs)"

run_l --merge-remote origin/tgt --merge tgt >"$CASE/merge-self-origin.log" 2>&1
rc=$?
OUT="$CASE/merge-self-origin.log"
expect_eq 'merge-remote origin/TARGET with source TARGET is still a self-source (exit 2)' 2 "$rc"
expect_grep_fixed 'merge-remote origin/ self-source refusal names the remote branch' "cannot merge remote branch 'tgt' into itself" "$CASE/merge-self-origin.log"
expect_no_file 'merge-remote origin/ self-source refusal creates no branch repository' "$BR"

expect_rc '--merge-remote without any --merge is refused' 2 run_l --merge-remote tgt
expect_grep_fixed 'merge-remote without --merge says it needs at least one source' '--merge-remote needs at least one --merge SOURCE' "$OUT"
expect_rc '--merge-remote without a value is refused' 2 run_l --merge-remote
expect_grep_fixed 'merge-remote without a value says it needs a remote target branch' '--merge-remote needs a remote target branch' "$OUT"
expect_no_file 'merge-remote usage refusals create no branch repository' "$BR"
expect_eq 'merge-remote usage refusals leave the remote unchanged' "$remote_before" "$(remote_refs)"

# --- conflict with no local target: created local target deleted again -------
new_remote_case merge-remote-conflict-deleted
add_remote_branch tgt 2022 base.txt 'tgt base change' 'tgt base commit'
add_remote_branch s_clean 2022 clean.txt 'clean content' 's_clean commit'
add_remote_branch s_conf 2022 base.txt 'conflicting change' 's_conf commit'
tgt_tip=$(remote_tip tgt)
remote_before=$(remote_refs)
run_l --merge-remote tgt --merge s_clean --merge s_conf >"$CASE/merge-conflict.log" 2>&1
rc=$?
OUT="$CASE/merge-conflict.log"
expect_eq 'merge-remote conflict with no local target exits 4' 4 "$rc"
expect_grep_fixed 'merge-remote conflict prints the earlier clean source merged' "source 's_clean': merged" "$CASE/merge-conflict.log"
expect_grep_fixed 'merge-remote conflict title says nothing was pushed' "auto-merge failed for source 's_conf' into remote branch 'tgt' (conflict or merge error); NOTHING was pushed" "$CASE/merge-conflict.log"
expect_grep_fixed 'merge-remote conflict says the created local target was removed again' "Local branch 'tgt' was removed again; the remote branch was not changed." "$CASE/merge-conflict.log"
expect_grep_fixed 'merge-remote conflict hint says only clean merges are performed' 'Only clean/auto-merge-able merges are performed' "$CASE/merge-conflict.log"
expect_grep_fixed 'merge-remote conflict hint points at --branch-list' 'Inspect the source branch: m2tw-latest-build --branch-list' "$CASE/merge-conflict.log"
expect_grep 'merge-remote conflict output includes the git merge output' 'CONFLICT|Merge conflict' "$CASE/merge-conflict.log"
expect_eq 'merge-remote conflict removes the local target created by this run' '' "$(branch_tip tgt)"
expect_eq 'merge-remote conflict leaves the remote target tip unchanged' "$tgt_tip" "$(remote_tip tgt)"
expect_eq 'merge-remote conflict leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote conflict (created local deleted)'

# --- conflict with an existing local target: restored to its old tip ---------
new_remote_case merge-remote-conflict-restored
expect_ok 'fixture: merge-remote conflict local tgt first' run_l --create-branch tgt --from 2022
local_before=$(branch_tip tgt)
add_remote_branch tgt 2022 base.txt 'tgt base change' 'tgt base commit'
add_remote_branch s_clean 2022 clean.txt 'clean content' 's_clean commit'
add_remote_branch s_conf 2022 base.txt 'conflicting change' 's_conf commit'
tgt_tip=$(remote_tip tgt)
remote_before=$(remote_refs)
run_l --merge-remote tgt --merge s_clean --merge s_conf >"$CASE/merge-conflict-restore.log" 2>&1
rc=$?
OUT="$CASE/merge-conflict-restore.log"
expect_eq 'merge-remote conflict with an existing local target exits 4' 4 "$rc"
expect_grep_fixed 'merge-remote conflict prints the earlier clean source merged' "source 's_clean': merged" "$CASE/merge-conflict-restore.log"
expect_grep_fixed 'merge-remote conflict title says nothing was pushed' "auto-merge failed for source 's_conf' into remote branch 'tgt' (conflict or merge error); NOTHING was pushed" "$CASE/merge-conflict-restore.log"
expect_grep_fixed 'merge-remote conflict says the local target was restored to its pre-operation tip' "Local branch 'tgt' was restored to ${local_before:0:12}; the remote branch was not changed." "$CASE/merge-conflict-restore.log"
expect_eq 'merge-remote conflict restores the local target tip' "$local_before" "$(branch_tip tgt)"
expect_eq 'merge-remote conflict restored local target has no clean content' '' "$(git -C "$BR" show tgt:clean.txt 2>/dev/null || true)"
expect_eq 'merge-remote conflict leaves the remote target tip unchanged' "$tgt_tip" "$(remote_tip tgt)"
expect_eq 'merge-remote conflict leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote conflict (existing local restored)'

# --- push rejected (no local target): created local target deleted again -----
new_remote_case merge-remote-push-reject-deleted
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
tgt_tip=$(remote_tip tgt)
remote_before=$(remote_refs)
if reject_push_ref tgt; then
    pass 'fixture: update hook rejects only refs/heads/tgt'
else
    fail 'fixture: update hook rejects only refs/heads/tgt'
fi
run_l --merge-remote tgt --merge s1 >"$CASE/merge-push-reject.log" 2>&1
rc=$?
OUT="$CASE/merge-push-reject.log"
expect_eq 'merge-remote with a rejected target push exits 4' 4 "$rc"
expect_grep_fixed 'merge-remote push failure prints the source line before failing' "source 's1': merged" "$CASE/merge-push-reject.log"
expect_grep_fixed 'merge-remote push failure says the remote branch was not changed' "pushing remote branch 'tgt' failed; the remote branch was not changed" "$CASE/merge-push-reject.log"
expect_grep 'merge-remote push failure shows git output hints' 'git said:' "$CASE/merge-push-reject.log"
expect_grep_fixed 'merge-remote push failure says the created local target was removed again' "Local branch 'tgt' was removed again; the remote branch was not changed." "$CASE/merge-push-reject.log"
expect_grep_fixed 'merge-remote push failure tells the user to rerun after checking the remote' 'Run the merge again after checking the remote branch' "$CASE/merge-push-reject.log"
expect_eq 'merge-remote push failure removes the local target created by this run' '' "$(branch_tip tgt)"
expect_eq 'merge-remote push failure leaves the remote target tip unchanged' "$tgt_tip" "$(remote_tip tgt)"
expect_eq 'merge-remote push failure leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote push rejection (created local deleted)'
clear_push_hook

# --- push rejected (existing local target): restored to its old tip ----------
new_remote_case merge-remote-push-reject-restored
expect_ok 'fixture: push-reject-restored local tgt' run_l --create-branch tgt --from 2022
local_before=$(branch_tip tgt)
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
tgt_tip=$(remote_tip tgt)
remote_before=$(remote_refs)
if reject_push_ref tgt; then
    pass 'fixture: update hook rejects only refs/heads/tgt (existing local target)'
else
    fail 'fixture: update hook rejects only refs/heads/tgt (existing local target)'
fi
run_l --merge-remote tgt --merge s1 >"$CASE/merge-push-reject-restore.log" 2>&1
rc=$?
OUT="$CASE/merge-push-reject-restore.log"
expect_eq 'merge-remote push rejection with an existing local target exits 4' 4 "$rc"
expect_grep_fixed 'merge-remote push rejection says the remote branch was not changed' "pushing remote branch 'tgt' failed; the remote branch was not changed" "$CASE/merge-push-reject-restore.log"
expect_grep_fixed 'merge-remote push rejection says the local target was restored' "Local branch 'tgt' was restored to ${local_before:0:12}; the remote branch was not changed." "$CASE/merge-push-reject-restore.log"
expect_eq 'merge-remote push rejection restores the local target tip' "$local_before" "$(branch_tip tgt)"
expect_eq 'merge-remote push rejection leaves the remote target tip unchanged' "$tgt_tip" "$(remote_tip tgt)"
expect_eq 'merge-remote push rejection leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote push rejection (existing local restored)'
clear_push_hook

# a retry after the rejection is cleared succeeds
run_l --merge-remote tgt --merge s1 >"$CASE/merge-push-reject-retry.log" 2>&1
rc=$?
OUT="$CASE/merge-push-reject-retry.log"
expect_eq 'merge-remote succeeds again after the push rejection is cleared' 0 "$rc"
new_tip=$(remote_tip tgt)
expect_eq 'merge-remote retry leaves the local target at the merged remote tip' "$new_tip" "$(branch_tip tgt)"
expect_eq 'merge-remote retry local target has the source content' 's1 content' "$(git -C "$BR" show tgt:s1.txt 2>/dev/null)"
expect_grep_fixed 'merge-remote retry final line says only the target was pushed' "only remote branch 'tgt' was pushed (nothing else was changed)." "$CASE/merge-push-reject-retry.log"
expect_merge_clean 'merge-remote retry after push rejection'

# --- missing git identity: exit 4, local target unchanged, remote unchanged ---
new_remote_case merge-remote-identity
expect_ok 'fixture: merge-remote-identity local tgt' run_l --create-branch tgt --from 2022
local_before=$(branch_tip tgt)
add_remote_branch tgt 2022 tgt.txt 'tgt content' 'tgt commit'
add_remote_branch s1 2022 s1.txt 's1 content' 's1 commit'
remote_before=$(remote_refs)
EXTRA_ENV=(
    GIT_AUTHOR_NAME=
    GIT_AUTHOR_EMAIL=
    GIT_COMMITTER_NAME=
    GIT_COMMITTER_EMAIL=
    GIT_CONFIG_NOSYSTEM=1
    GIT_CONFIG_GLOBAL=/dev/null
)
run_l --merge-remote tgt --merge s1 >"$CASE/merge-identity.log" 2>&1
rc=$?
EXTRA_ENV=()
OUT="$CASE/merge-identity.log"
expect_eq 'merge-remote without a git identity exits 4' 4 "$rc"
expect_grep_i 'merge-remote missing-identity failure explains the identity' 'identity|user\.name|user\.email' "$CASE/merge-identity.log"
expect_eq 'merge-remote missing-identity failure leaves the local target at its pre-operation tip' "$local_before" "$(branch_tip tgt)"
expect_eq 'merge-remote missing-identity failure leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_merge_clean 'merge-remote missing identity'

printf '\n--- remote operations: argument validation ---\n'

# --- --push misuse and option combinations ----------------------------------
new_remote_case remote-operations-misuse
remote_before=$(remote_refs)
expect_rc 'bare --push is refused' 2 run_l --push
expect_grep_fixed 'bare --push misuse says it is only valid with --create-branch' '--push is only valid with --create-branch' "$OUT"
expect_rc '--merge-into with --push is refused' 2 run_l --merge-into t --push --merge 2022
expect_grep_fixed '--merge-into --push misuse says it is only valid with --create-branch' '--push is only valid with --create-branch' "$OUT"
expect_rc '--push-branch with --push is refused' 2 run_l --push-branch loc --push
expect_grep_fixed '--push-branch --push misuse says it is only valid with --create-branch' '--push is only valid with --create-branch' "$OUT"
expect_rc '--merge-remote with --push is refused' 2 run_l --merge-remote tgt --merge 2022 --push
expect_grep_fixed '--merge-remote --push misuse says it is only valid with --create-branch' '--push is only valid with --create-branch' "$OUT"
expect_rc '--branch-list with --push is refused' 2 run_l --branch-list --push
expect_grep_fixed '--branch-list --push misuse says it is only valid with --create-branch' '--push is only valid with --create-branch' "$OUT"
expect_rc 'build mode with --push is refused' 2 run_l --branch 2022 --push
expect_grep_fixed 'build-mode --push misuse says it is only valid with --create-branch' '--push is only valid with --create-branch' "$OUT"
expect_no_file '--push misuse creates no branch repository' "$BR"
expect_no_file '--push misuse creates no lock' "${BR}.lock"

# --merge misuse now names the remote-merge command too
expect_rc '--merge with --push-branch is refused' 2 run_l --push-branch loc --merge 2022
expect_grep_fixed '--merge with --push-branch names the valid merge commands' '--merge is only valid with --create-branch, --merge-into or --merge-remote' "$OUT"

# invalid remote names are refused before any repo/lock is created
expect_rc '--push-branch with an invalid name is refused' 2 run_l --push-branch 'bad..x'
expect_grep_fixed 'push-branch invalid name message' 'invalid branch name: bad..x' "$OUT"
expect_rc '--merge-remote with an invalid target name is refused' 2 run_l --merge-remote 'bad..t' --merge 2022
expect_grep_fixed 'merge-remote invalid target name message' 'invalid target remote branch name: bad..t' "$OUT"
expect_rc '--merge-remote with an invalid source name is refused' 2 run_l --merge-remote tgt --merge 'bad..s'
expect_grep_fixed 'merge-remote invalid source name message' 'invalid source remote branch name: bad..s' "$OUT"
expect_no_file 'invalid remote names create no branch repository' "$BR"
expect_no_file 'invalid remote names create no lock' "${BR}.lock"
expect_eq 'remote option misuse leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_no_file 'remote option misuse leaves no branch repository' "$BR"
expect_no_merge_temp 'remote option misuse leaves no .m2tw-merge.* temp dir'
expect_no_file 'remote option misuse leaves no legacy .merge-worktree' "${BR}.merge-worktree"

# --- Linux branch names are case-sensitive (Beta != beta; plain = remote) -----
new_remote_case remote-case-sensitive
base_tip=$(remote_tip 2022)
beta_tip=$(remote_tip beta)
expect_ok 'fixture: remote-case-sensitive local Beta' run_l --create-branch Beta --from 2022
expect_eq 'case-sensitive local Beta is created at the base tip' "$base_tip" "$(branch_tip Beta)"
expect_eq 'local Beta creation leaves remote beta unchanged' "$beta_tip" "$(remote_tip beta)"
expect_ok 'fixture: remote-case-sensitive push Beta' run_l --push-branch Beta
expect_eq 'push Beta creates remote Beta at its own tip' "$base_tip" "$(remote_tip Beta)"
expect_eq 'push Beta leaves remote beta unchanged' "$beta_tip" "$(remote_tip beta)"
others_before=$(remote_refs_except beta)
run_l --merge-remote beta --merge Beta >"$CASE/merge-case-sensitive.log" 2>&1
rc=$?
OUT="$CASE/merge-case-sensitive.log"
expect_eq 'merge-remote treats beta and Beta as distinct remote branches (exit 0)' 0 "$rc"
expect_grep_fixed 'merge-remote case-sensitive source line uses Beta' "source 'Beta': already up to date" "$CASE/merge-case-sensitive.log"
expect_grep_fixed 'merge-remote case-sensitive target line uses beta' "remote branch 'beta' is already up to date at ${beta_tip:0:12}" "$CASE/merge-case-sensitive.log"
expect_eq 'merge-remote case-sensitive leaves remote beta unchanged' "$beta_tip" "$(remote_tip beta)"
expect_eq 'merge-remote case-sensitive leaves remote Beta unchanged' "$base_tip" "$(remote_tip Beta)"
expect_eq 'merge-remote case-sensitive leaves other remote refs unchanged' "$others_before" "$(remote_refs_except beta)"
expect_merge_clean 'merge-remote case-sensitive'

# ===========================================================================
# 4e. v0.0030 branch descriptions, notes, description file and PR info
# ===========================================================================
printf '\n--- v0.0030 branch descriptions: local ---\n'

# --- local branches: note > description file > commit subject ---------------
new_case desc-local
TMPDIR_CASE="$CASE/tmpdir"
mkdir -p "$TMPDIR_CASE"
expect_ok 'fixture: desc-local locfile' run_l --create-branch locfile --from 2022
add_local_commit locfile .github/branch-description.md '  Local file description  ' 'locfile commit'
locfile_tip=$(branch_tip locfile)
expect_ok 'fixture: desc-local locplain' run_l --create-branch locplain --from 2022
add_local_commit locplain plain.txt 'plain' 'locplain commit'
locplain_tip=$(branch_tip locplain)
expect_ok 'fixture: desc-local locblank' run_l --create-branch locblank --from 2022
add_local_commit locblank .github/branch-description.md '   ' 'locblank commit'
locblank_tip=$(branch_tip locblank)
up_before=$(upstream_refs)
refs_before=$(branch_refs)

run_l --set-branch-description locfile 'Local note over file' >"$CASE/set-local.log" 2>&1
rc=$?
OUT="$CASE/set-local.log"
expect_eq 'set local description exits 0' 0 "$rc"
expect_grep_fixed 'set local description prints the set line' "description set for local branch 'locfile'" "$CASE/set-local.log"
expect_eq 'set local description stores branch.<name>.description' 'Local note over file' "$(git -C "$BR" config --get branch.locfile.description 2>/dev/null)"
expect_eq 'set local description does not change branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'set local description does not write to origin' "$up_before" "$(upstream_refs)"

cfg_before=$(git -C "$BR" config --list 2>/dev/null)
JSON="$CASE/list1.json"
ERR="$CASE/list1.err"
EXTRA_ENV=(TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$ERR"
EXTRA_ENV=()
OUT="$ERR"
expect_eq 'desc-local --branch-list --json exits 0' 0 "$?"
expect_bl_valid 'desc-local list JSON has the full v0.0030 schema' "$JSON"
expect_eq 'local note is exposed raw' 'Local note over file' "$(bl_ent "$JSON" local locfile note)"
expect_eq 'local note wins over the description file' 'Local note over file' "$(bl_ent "$JSON" local locfile description)"
expect_eq 'local note source is note' 'note' "$(bl_ent "$JSON" local locfile description_source)"
expect_eq 'local description_file is still reported when the file was found' '.github/branch-description.md' "$(bl_ent "$JSON" local locfile description_file)"
expect_eq 'local automatic subject is kept beside the note' 'locfile commit' "$(bl_ent "$JSON" local locfile subject)"
expect_eq 'local automatic author is the commit author' 'tests' "$(bl_ent "$JSON" local locfile author)"
date_val=$(bl_ent "$JSON" local locfile date)
if printf '%s' "$date_val" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}:[0-9]{2}'; then
    pass 'local automatic date is an ISO 8601 timestamp'
else
    fail "local automatic date is an ISO 8601 timestamp (got '$date_val')"
fi
expect_eq 'local description without note/file falls back to the commit subject' 'locplain commit' "$(bl_ent "$JSON" local locplain description)"
expect_eq 'local commit fallback source is commit' 'commit' "$(bl_ent "$JSON" local locplain description_source)"
expect_eq 'local commit fallback has an empty note' '' "$(bl_ent "$JSON" local locplain note)"
expect_eq 'local commit fallback has no description_file' '' "$(bl_ent "$JSON" local locplain description_file)"
expect_eq 'local empty description file counts as absent (commit fallback)' 'locblank commit' "$(bl_ent "$JSON" local locblank description)"
expect_eq 'local empty description file source is commit' 'commit' "$(bl_ent "$JSON" local locblank description_source)"
expect_eq 'local empty description file has no description_file' '' "$(bl_ent "$JSON" local locblank description_file)"
expect_eq 'local-path remote without M2TW_PR_REPO_SLUG has no pr_error' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'readable local-path remote has no remote_error' '' "$(bl_get field "$JSON" remote_error)"
expect_eq 'desc-local list does not change the branch-repo config' "$cfg_before" "$(git -C "$BR" config --list 2>/dev/null)"
expect_eq 'desc-local list does not change branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'desc-local list leaves the state dir untouched' '' "$(ls -A "$ST" 2>/dev/null)"
expect_eq 'desc-local list leaves the clones dir untouched' '' "$(ls -A "$CL" 2>/dev/null)"
expect_eq 'desc-local list removes its temp files/cache' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

run_l --branch-list >"$CASE/list1.txt" 2>"$CASE/list1.txt.err"
OUT="$CASE/list1.txt.err"
expect_eq 'desc-local plain --branch-list exits 0' 0 "$?"
expect_grep 'plain local line is name short description (note wins)' "^  locfile +${locfile_tip:0:8}  Local note over file\$" "$CASE/list1.txt"
expect_grep 'plain local line falls back to the commit subject' "^  locplain +${locplain_tip:0:8}  locplain commit\$" "$CASE/list1.txt"
expect_grep 'plain local line ignores an empty description file' "^  locblank +${locblank_tip:0:8}  locblank commit\$" "$CASE/list1.txt"

run_l --set-branch-description locfile '' >"$CASE/clear-local.log" 2>&1
rc=$?
OUT="$CASE/clear-local.log"
expect_eq 'clear local description exits 0' 0 "$rc"
expect_grep_fixed 'clear local description prints the cleared line' "description cleared for local branch 'locfile'" "$CASE/clear-local.log"
if git -C "$BR" config --get branch.locfile.description >/dev/null 2>&1; then
    fail 'clear local description unsets branch.<name>.description'
else
    pass 'clear local description unsets branch.<name>.description'
fi
JSON="$CASE/list2.json"
EXTRA_ENV=(TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/list2.err"
EXTRA_ENV=()
OUT="$CASE/list2.err"
expect_eq 'desc-local list after clear exits 0' 0 "$?"
expect_eq 'clearing the note falls back to the description file' 'Local file description' "$(bl_ent "$JSON" local locfile description)"
expect_eq 'description file source is file' 'file' "$(bl_ent "$JSON" local locfile description_source)"
expect_eq 'description file path is reported for the file source' '.github/branch-description.md' "$(bl_ent "$JSON" local locfile description_file)"
expect_eq 'cleared note is empty in JSON' '' "$(bl_ent "$JSON" local locfile note)"

# note on a plain branch; direct git-config note is honoured too
run_l --set-branch-description locplain 'Plain note text' >"$CASE/set-plain.log" 2>&1
rc=$?
OUT="$CASE/set-plain.log"
expect_eq 'set plain local description exits 0' 0 "$rc"
run_l --branch-list --json >"$CASE/list3.json" 2>"$CASE/list3.err"
expect_eq 'desc-local list with plain note exits 0' 0 "$?"
expect_eq 'plain note wins over the commit subject' 'Plain note text' "$(bl_ent "$CASE/list3.json" local locplain description)"
expect_eq 'plain note source is note' 'note' "$(bl_ent "$CASE/list3.json" local locplain description_source)"
expect_eq 'plain note has no description_file' '' "$(bl_ent "$CASE/list3.json" local locplain description_file)"
run_l --set-branch-description locplain '' >/dev/null 2>&1
git -C "$BR" config branch.locplain.description 'Direct config note'
run_l --branch-list --json >"$CASE/list4.json" 2>"$CASE/list4.err"
expect_eq 'desc-local list with a direct git-config note exits 0' 0 "$?"
expect_eq 'note read from branch.<name>.description directly is honoured' 'Direct config note' "$(bl_ent "$CASE/list4.json" local locplain description)"
expect_eq 'direct config note source is note' 'note' "$(bl_ent "$CASE/list4.json" local locplain description_source)"
run_l --set-branch-description locplain '' >/dev/null 2>&1

printf '\n--- v0.0030 branch descriptions: remote metadata and notes ---\n'

# --- remote local-path metadata (subject/author/date) + description file ----
new_remote_case desc-remote
add_remote_branch rfile 2022 .github/branch-description.md 'Remote file description' 'rfile commit'
add_remote_branch rplain 2022 plain.txt 'plain' 'rplain commit'
add_remote_branch rnote 2022 .github/branch-description.md 'Remote file description for rnote' 'rnote commit'
rfile_tip=$(remote_tip rfile)
rplain_tip=$(remote_tip rplain)
rnote_tip=$(remote_tip rnote)
remote_before=$(remote_refs)

run_l --set-remote-branch-description rnote 'Remote note text' >"$CASE/set-remote.log" 2>&1
rc=$?
OUT="$CASE/set-remote.log"
expect_eq 'set remote description exits 0' 0 "$rc"
expect_grep_fixed 'set remote description prints the set line' "description set for remote branch 'rnote'" "$CASE/set-remote.log"
expect_eq 'set remote description stores m2tw-remote.<name>.description' 'Remote note text' "$(git -C "$BR" config --get m2tw-remote.rnote.description 2>/dev/null)"
expect_eq 'set remote description does not write to the remote' "$remote_before" "$(remote_refs)"
expect_eq 'set remote description does not create a local branch' '' "$(branch_tip rnote)"

run_l --set-remote-branch-description origin/rplain 'Origin stripped note' >"$CASE/set-remote-origin.log" 2>&1
rc=$?
OUT="$CASE/set-remote-origin.log"
expect_eq 'set remote description with origin/ prefix exits 0' 0 "$rc"
expect_grep_fixed 'set remote description with origin/ prints the stripped name' "description set for remote branch 'rplain'" "$CASE/set-remote-origin.log"
expect_eq 'set remote description with origin/ stores under the stripped name' 'Origin stripped note' "$(git -C "$BR" config --get m2tw-remote.rplain.description 2>/dev/null)"
if git -C "$BR" config --get 'm2tw-remote.origin/rplain.description' >/dev/null 2>&1; then
    fail 'set remote description with origin/ does not store an origin/ key'
else
    pass 'set remote description with origin/ does not store an origin/ key'
fi

cfg_before=$(git -C "$BR" config --list 2>/dev/null)
TMPDIR_CASE="$CASE/tmpdir"
mkdir -p "$TMPDIR_CASE"
JSON="$CASE/list1.json"
EXTRA_ENV=(TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/list1.err"
EXTRA_ENV=()
OUT="$CASE/list1.err"
expect_eq 'desc-remote --branch-list --json exits 0' 0 "$?"
expect_bl_valid 'desc-remote list JSON has the full v0.0030 schema' "$JSON"
expect_eq 'remote local-path subject comes from the remote tip' 'rfile commit' "$(bl_ent "$JSON" remote rfile subject)"
expect_eq 'remote local-path author comes from the remote tip' 'tests' "$(bl_ent "$JSON" remote rfile author)"
date_val=$(bl_ent "$JSON" remote rfile date)
if printf '%s' "$date_val" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}:[0-9]{2}'; then
    pass 'remote local-path date is an ISO 8601 timestamp'
else
    fail "remote local-path date is an ISO 8601 timestamp (got '$date_val')"
fi
expect_eq 'remote description file wins over the commit subject' 'Remote file description' "$(bl_ent "$JSON" remote rfile description)"
expect_eq 'remote description file source is file' 'file' "$(bl_ent "$JSON" remote rfile description_source)"
expect_eq 'remote description file path is reported' '.github/branch-description.md' "$(bl_ent "$JSON" remote rfile description_file)"
expect_eq 'remote description file leaves note empty' '' "$(bl_ent "$JSON" remote rfile note)"
expect_eq 'remote file branch has no PR' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'remote note wins over the description file' 'Remote note text' "$(bl_ent "$JSON" remote rnote description)"
expect_eq 'remote note source is note' 'note' "$(bl_ent "$JSON" remote rnote description_source)"
expect_eq 'remote note is exposed raw' 'Remote note text' "$(bl_ent "$JSON" remote rnote note)"
expect_eq 'remote description_file still reported when the file was found under a note' '.github/branch-description.md' "$(bl_ent "$JSON" remote rnote description_file)"
expect_eq 'remote origin/ note is stored under the remote name' 'Origin stripped note' "$(bl_ent "$JSON" remote rplain description)"
expect_eq 'remote origin/ note source is note' 'note' "$(bl_ent "$JSON" remote rplain description_source)"
expect_eq 'remote origin/ note has no description_file' '' "$(bl_ent "$JSON" remote rplain description_file)"
expect_eq 'remote branch without note/file/PR falls back to the commit subject' 'base commit on 2022' "$(bl_ent "$JSON" remote 2022 description)"
expect_eq 'remote commit fallback source is commit' 'commit' "$(bl_ent "$JSON" remote 2022 description_source)"
expect_eq 'remote commit fallback has no note' '' "$(bl_ent "$JSON" remote 2022 note)"
expect_eq 'remote commit fallback has no description_file' '' "$(bl_ent "$JSON" remote 2022 description_file)"
expect_eq 'desc-remote list has no remote_error' '' "$(bl_get field "$JSON" remote_error)"
expect_eq 'desc-remote list has no pr_error without a slug' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'desc-remote list does not change the branch-repo config' "$cfg_before" "$(git -C "$BR" config --list 2>/dev/null)"
expect_eq 'desc-remote list leaves the remote refs unchanged' "$remote_before" "$(remote_refs)"
expect_eq 'desc-remote list leaves the state dir untouched' '' "$(ls -A "$ST" 2>/dev/null)"
expect_eq 'desc-remote list leaves the clones dir untouched' '' "$(ls -A "$CL" 2>/dev/null)"
expect_eq 'desc-remote list removes its temp files/cache' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

run_l --branch-list >"$CASE/list1.txt" 2>"$CASE/list1.txt.err"
OUT="$CASE/list1.txt.err"
expect_eq 'desc-remote plain --branch-list exits 0' 0 "$?"
expect_grep 'plain remote line is name short description (file)' "^  rfile +${rfile_tip:0:8}  Remote file description\$" "$CASE/list1.txt"
expect_grep 'plain remote line shows the note' "^  rnote +${rnote_tip:0:8}  Remote note text\$" "$CASE/list1.txt"
expect_grep 'plain remote line shows the origin/ note under the plain name' "^  rplain +${rplain_tip:0:8}  Origin stripped note\$" "$CASE/list1.txt"
expect_grep 'plain remote line falls back to the commit subject' '^  2022 +[0-9a-f]{8}  base commit on 2022$' "$CASE/list1.txt"

run_l --set-remote-branch-description rnote '' >"$CASE/clear-remote.log" 2>&1
rc=$?
OUT="$CASE/clear-remote.log"
expect_eq 'clear remote description exits 0' 0 "$rc"
expect_grep_fixed 'clear remote description prints the cleared line' "description cleared for remote branch 'rnote'" "$CASE/clear-remote.log"
if git -C "$BR" config --get m2tw-remote.rnote.description >/dev/null 2>&1; then
    fail 'clear remote description unsets m2tw-remote.<name>.description'
else
    pass 'clear remote description unsets m2tw-remote.<name>.description'
fi
run_l --branch-list --json >"$CASE/list2.json" 2>"$CASE/list2.err"
expect_eq 'desc-remote list after clear exits 0' 0 "$?"
expect_eq 'clearing the remote note falls back to the description file' 'Remote file description for rnote' "$(bl_ent "$CASE/list2.json" remote rnote description)"
expect_eq 'remote fallback after clear is the file source' 'file' "$(bl_ent "$CASE/list2.json" remote rnote description_source)"
expect_eq 'cleared remote note is empty in JSON' '' "$(bl_ent "$CASE/list2.json" remote rnote note)"

run_l --set-remote-branch-description origin/rplain '' >"$CASE/clear-remote-plain.log" 2>&1
expect_eq 'clear remote description with origin/ prefix exits 0' 0 "$?"
run_l --branch-list --json >"$CASE/list3.json" 2>"$CASE/list3.err"
expect_eq 'clearing the origin/ note falls back to the commit subject' 'rplain commit' "$(bl_ent "$CASE/list3.json" remote rplain description)"
expect_eq 'cleared origin/ note source is commit' 'commit' "$(bl_ent "$CASE/list3.json" remote rplain description_source)"
expect_eq 'clearing remote notes never writes to the remote' "$remote_before" "$(remote_refs)"

# --- a remote note needs no remote lookup and initialises the branch repo ---
new_remote_case desc-remote-offline
REPO_URL="$CASE/no-such-remote"
run_l --set-remote-branch-description ghost 'Ghost note' >"$CASE/offline-set.log" 2>&1
rc=$?
OUT="$CASE/offline-set.log"
expect_eq 'set remote note with an unreachable remote exits 0' 0 "$rc"
expect_grep_fixed 'set remote note offline prints the set line' "description set for remote branch 'ghost'" "$CASE/offline-set.log"
expect_eq 'set remote note initialises the branch repository' true "$(git -C "$BR" rev-parse --is-bare-repository 2>/dev/null)"
expect_eq 'set remote note offline stores m2tw-remote.<name>.description' 'Ghost note' "$(git -C "$BR" config --get m2tw-remote.ghost.description 2>/dev/null)"
expect_eq 'set remote note creates no local branch' '' "$(branch_tip ghost)"
run_l --branch-list --json >"$CASE/offline-list.json" 2>"$CASE/offline-list.err"
rc=$?
OUT="$CASE/offline-list.err"
expect_eq 'branch-list with an unreachable remote still exits 0 after a note' 0 "$rc"
expect_bl_valid 'unreachable-remote list JSON is valid with a note set' "$CASE/offline-list.json"
expect_eq 'unreachable remote: pr_error is empty (no slug)' '' "$(bl_get field "$CASE/offline-list.json" pr_error)"
expect_substr 'unreachable remote: remote_error is reported' "$(bl_get field "$CASE/offline-list.json" remote_error)" 'cannot read remote branch metadata'
run_l --set-remote-branch-description ghost '' >"$CASE/offline-clear.log" 2>&1
rc=$?
OUT="$CASE/offline-clear.log"
expect_eq 'clear remote note offline exits 0' 0 "$rc"
expect_grep_fixed 'clear remote note offline prints the cleared line' "description cleared for remote branch 'ghost'" "$CASE/offline-clear.log"
if git -C "$BR" config --get m2tw-remote.ghost.description >/dev/null 2>&1; then
    fail 'clear remote note offline unsets m2tw-remote.<name>.description'
else
    pass 'clear remote note offline unsets m2tw-remote.<name>.description'
fi

printf '\n--- v0.0030 branch descriptions: PR info via fake gh ---\n'

# --- PR selection, marker forms, marker > file > PR title > commit precedence
new_remote_case desc-pr
add_remote_branch pr-marker 2022 .github/branch-description.md 'File description for pr-marker' 'pr-marker commit'
add_remote_branch pr-html 2022 marker.txt 'x' 'pr-html commit'
add_remote_branch pr-lower 2022 marker.txt 'x' 'pr-lower commit'
add_remote_branch pr-file 2022 .github/branch-description.md 'Remote file beats PR title' 'pr-file commit'
add_remote_branch pr-title 2022 plain.txt 'x' 'pr-title commit'
add_remote_branch pr-note 2022 .github/branch-description.md 'File loses to note' 'pr-note commit'
add_remote_branch pr-open 2022 plain.txt 'x' 'pr-open commit'
add_remote_branch pr-multi 2022 plain.txt 'x' 'pr-multi commit'
add_remote_branch pr-closed 2022 plain.txt 'x' 'pr-closed commit'
add_remote_branch pr-none 2022 plain.txt 'x' 'pr-none commit'
expect_ok 'fixture: desc-pr remote note for pr-note' run_l --set-remote-branch-description pr-note 'Remote note wins'
GH_BIN="$CASE/gh"
GH_ARGS="$CASE/gh-args.log"
PRS="$CASE/prs.json"
: >"$GH_ARGS"
cat >"$PRS" <<'JSON'
[
 {"number": 7, "title": "Marker PR title", "body": "Some body text\n\nBranch-Description: Marker text from PR body\n\nmore text", "headRefName": "pr-marker", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/7", "updatedAt": "2025-01-02T03:04:05Z"},
 {"number": 8, "title": "HTML marker title", "body": "Intro\n<!-- Branch-Description: HTML marker text -->\n", "headRefName": "pr-html", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/8", "updatedAt": "2025-01-02T03:04:05Z"},
 {"number": 9, "title": "Lower key title", "body": "branch-description: lower key text", "headRefName": "pr-lower", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/9", "updatedAt": "2025-01-02T03:04:05Z"},
 {"number": 10, "title": "PR title should lose to file", "body": "no marker here", "headRefName": "pr-file", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/10", "updatedAt": "2025-01-02T03:04:05Z"},
 {"number": 11, "title": "PR title fallback", "body": "no marker here", "headRefName": "pr-title", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/11", "updatedAt": "2025-01-02T03:04:05Z"},
 {"number": 12, "title": "PR title loses to note", "body": "Branch-Description: Marker loses to note", "headRefName": "pr-note", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/12", "updatedAt": "2025-01-02T03:04:05Z"},
 {"number": 20, "title": "Closed newer title", "body": "", "headRefName": "pr-open", "state": "CLOSED", "isDraft": false, "url": "https://example.invalid/pr/20", "updatedAt": "2025-06-01T00:00:00Z"},
 {"number": 21, "title": "Open older title", "body": "", "headRefName": "pr-open", "state": "OPEN", "isDraft": true, "url": "https://example.invalid/pr/21", "updatedAt": "2024-01-01T00:00:00Z"},
 {"number": 30, "title": "Open old title", "body": "", "headRefName": "pr-multi", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/30", "updatedAt": "2025-01-01T00:00:00Z"},
 {"number": 31, "title": "Open new title", "body": "", "headRefName": "pr-multi", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/31", "updatedAt": "2025-05-01T00:00:00Z"},
 {"number": 40, "title": "Merged older title", "body": "", "headRefName": "pr-closed", "state": "MERGED", "isDraft": false, "url": "https://example.invalid/pr/40", "updatedAt": "2025-01-01T00:00:00Z"},
 {"number": 41, "title": "Closed newest title", "body": "", "headRefName": "pr-closed", "state": "CLOSED", "isDraft": false, "url": "https://example.invalid/pr/41", "updatedAt": "2025-03-01T00:00:00Z"}
]
JSON
write_fake_gh "$GH_BIN" "$PRS" "$GH_ARGS"
TMPDIR_CASE="$CASE/tmpdir"
mkdir -p "$TMPDIR_CASE"
up_before=$(upstream_refs)
refs_before=$(branch_refs)
cfg_before=$(git -C "$BR" config --list 2>/dev/null)
JSON="$CASE/list.json"
ERR="$CASE/list.err"
EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo" TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$ERR"
rc=$?
EXTRA_ENV=()
OUT="$ERR"
expect_eq 'desc-pr --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'desc-pr list JSON has the full v0.0030 schema' "$JSON"
expect_eq 'desc-pr pr_error is empty for a successful gh lookup' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'desc-pr remote_error is empty for a readable local-path remote' '' "$(bl_get field "$JSON" remote_error)"

# gh invocation: one call with the documented arguments
expected_gh="pr list --repo owner/repo --state all --limit 1000 --json number,title,body,headRefName,state,isDraft,url,updatedAt"
expect_eq 'desc-pr calls gh exactly once' 1 "$(wc -l <"$GH_ARGS" 2>/dev/null || echo 0)"
expect_eq 'desc-pr passes the documented gh arguments' "$expected_gh" "$(cat "$GH_ARGS" 2>/dev/null)"

# PR body marker wins over the description file and PR title
expect_eq 'PR line marker becomes the description' 'Marker text from PR body' "$(bl_ent "$JSON" remote pr-marker description)"
expect_eq 'PR line marker source is pr-marker' 'pr-marker' "$(bl_ent "$JSON" remote pr-marker description_source)"
expect_eq 'PR line marker is exposed as branch_description' 'Marker text from PR body' "$(bl_ent "$JSON" remote pr-marker pr.branch_description)"
expect_eq 'PR line marker PR number' '7' "$(bl_ent "$JSON" remote pr-marker pr.number)"
expect_eq 'PR line marker PR title' 'Marker PR title' "$(bl_ent "$JSON" remote pr-marker pr.title)"
expect_eq 'PR line marker PR state' 'OPEN' "$(bl_ent "$JSON" remote pr-marker pr.state)"
expect_eq 'PR line marker PR is_draft' 'false' "$(bl_ent "$JSON" remote pr-marker pr.is_draft)"
expect_eq 'PR line marker PR url' 'https://example.invalid/pr/7' "$(bl_ent "$JSON" remote pr-marker pr.url)"
expect_eq 'PR marker branch still reports the description file it found' '.github/branch-description.md' "$(bl_ent "$JSON" remote pr-marker description_file)"
expect_eq 'HTML-comment marker becomes the description' 'HTML marker text' "$(bl_ent "$JSON" remote pr-html description)"
expect_eq 'HTML-comment marker source is pr-marker' 'pr-marker' "$(bl_ent "$JSON" remote pr-html description_source)"
expect_eq 'HTML-comment marker is exposed as branch_description' 'HTML marker text' "$(bl_ent "$JSON" remote pr-html pr.branch_description)"
expect_eq 'case-insensitive marker key becomes the description' 'lower key text' "$(bl_ent "$JSON" remote pr-lower description)"
expect_eq 'case-insensitive marker key source is pr-marker' 'pr-marker' "$(bl_ent "$JSON" remote pr-lower description_source)"

# file beats PR title; PR title beats commit subject
expect_eq 'description file beats the PR title' 'Remote file beats PR title' "$(bl_ent "$JSON" remote pr-file description)"
expect_eq 'description file source is file even with a PR title' 'file' "$(bl_ent "$JSON" remote pr-file description_source)"
expect_eq 'PR title is still exposed beside the file description' 'PR title should lose to file' "$(bl_ent "$JSON" remote pr-file pr.title)"
expect_eq 'PR without marker exposes an empty branch_description' '' "$(bl_ent "$JSON" remote pr-file pr.branch_description)"
expect_eq 'PR title becomes the description when no marker/file/note exists' 'PR title fallback' "$(bl_ent "$JSON" remote pr-title description)"
expect_eq 'PR title fallback source is pr-title' 'pr-title' "$(bl_ent "$JSON" remote pr-title description_source)"
expect_eq 'PR title fallback has no description_file' '' "$(bl_ent "$JSON" remote pr-title description_file)"
expect_eq 'PR title fallback exposes the PR title' 'PR title fallback' "$(bl_ent "$JSON" remote pr-title pr.title)"
expect_eq 'PR title fallback has an empty branch_description' '' "$(bl_ent "$JSON" remote pr-title pr.branch_description)"

# note wins over the PR marker
expect_eq 'remote note wins over the PR marker' 'Remote note wins' "$(bl_ent "$JSON" remote pr-note description)"
expect_eq 'remote note source is note even with a PR marker' 'note' "$(bl_ent "$JSON" remote pr-note description_source)"
expect_eq 'remote note is exposed raw with a PR present' 'Remote note wins' "$(bl_ent "$JSON" remote pr-note note)"
expect_eq 'PR marker is still exposed beside the winning note' 'Marker loses to note' "$(bl_ent "$JSON" remote pr-note pr.branch_description)"
expect_eq 'PR title is still exposed beside the winning note' 'PR title loses to note' "$(bl_ent "$JSON" remote pr-note pr.title)"

# selection: OPEN preferred (even if older); otherwise newest updatedAt
expect_eq 'PR selection prefers an OPEN PR over a newer CLOSED one' '21' "$(bl_ent "$JSON" remote pr-open pr.number)"
expect_eq 'PR selection OPEN state' 'OPEN' "$(bl_ent "$JSON" remote pr-open pr.state)"
expect_eq 'PR selection OPEN draft flag is exposed' 'true' "$(bl_ent "$JSON" remote pr-open pr.is_draft)"
expect_eq 'PR selection OPEN title' 'Open older title' "$(bl_ent "$JSON" remote pr-open pr.title)"
expect_eq 'PR selection among OPEN PRs takes the newest updatedAt' '31' "$(bl_ent "$JSON" remote pr-multi pr.number)"
expect_eq 'PR selection among OPEN PRs title' 'Open new title' "$(bl_ent "$JSON" remote pr-multi pr.title)"
expect_eq 'PR selection among non-OPEN PRs takes the newest updatedAt' '41' "$(bl_ent "$JSON" remote pr-closed pr.number)"
expect_eq 'PR selection among non-OPEN PRs state' 'CLOSED' "$(bl_ent "$JSON" remote pr-closed pr.state)"
expect_eq 'PR selection among non-OPEN PRs title' 'Closed newest title' "$(bl_ent "$JSON" remote pr-closed pr.title)"
expect_eq 'PR title fallback from the selected PR becomes the description' 'Open older title' "$(bl_ent "$JSON" remote pr-open description)"
expect_eq 'PR title fallback source for the selected PR is pr-title' 'pr-title' "$(bl_ent "$JSON" remote pr-open description_source)"
expect_eq 'PR title fallback is used for the newest non-OPEN PR' 'Closed newest title' "$(bl_ent "$JSON" remote pr-closed description)"

# branch with no PR
expect_eq 'branch with no PR has pr null' '' "$(bl_ent "$JSON" remote pr-none pr.number)"
expect_eq 'branch with no PR falls back to the commit subject' 'pr-none commit' "$(bl_ent "$JSON" remote pr-none description)"
expect_eq 'branch with no PR commit fallback source is commit' 'commit' "$(bl_ent "$JSON" remote pr-none description_source)"
expect_eq 'base remote branch with no PR has pr null' '' "$(bl_ent "$JSON" remote 2022 pr.number)"
expect_eq 'base remote branch with no PR falls back to its subject' 'base commit on 2022' "$(bl_ent "$JSON" remote 2022 description)"

expect_eq 'desc-pr list does not change the branch-repo config' "$cfg_before" "$(git -C "$BR" config --list 2>/dev/null)"
expect_eq 'desc-pr list does not change branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'desc-pr list does not write to origin' "$up_before" "$(upstream_refs)"
expect_eq 'desc-pr list leaves the state dir untouched' '' "$(ls -A "$ST" 2>/dev/null)"
expect_eq 'desc-pr list leaves the clones dir untouched' '' "$(ls -A "$CL" 2>/dev/null)"
expect_eq 'desc-pr list removes its temp files/cache' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo" TMPDIR="$TMPDIR_CASE")
run_l --branch-list >"$CASE/list.txt" 2>"$CASE/list.txt.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/list.txt.err"
expect_eq 'desc-pr plain --branch-list exits 0' 0 "$rc"
expect_grep 'plain remote line shows the PR marker description' '^  pr-marker +[0-9a-f]{8}  Marker text from PR body$' "$CASE/list.txt"
expect_grep 'plain remote line shows the PR title fallback' '^  pr-title +[0-9a-f]{8}  PR title fallback$' "$CASE/list.txt"
expect_grep 'plain remote line shows the note over the PR marker' '^  pr-note +[0-9a-f]{8}  Remote note wins$' "$CASE/list.txt"
expect_grep 'plain remote line shows the file over the PR title' '^  pr-file +[0-9a-f]{8}  Remote file beats PR title$' "$CASE/list.txt"

printf '\n--- v0.0030 branch descriptions: PR error handling ---\n'

# --- malformed/empty/failed/missing gh and no-slug behaviour -----------------
new_remote_case desc-pr-errors
add_remote_branch rfile 2022 .github/branch-description.md 'Remote file description' 'rfile commit'
add_remote_branch rplain 2022 plain.txt 'x' 'rplain commit'
expect_ok 'fixture: desc-pr-errors local loc' run_l --create-branch loc --from 2022
GH_BIN="$CASE/gh"
GH_ARGS="$CASE/gh-args.log"
PRS="$CASE/prs.json"
: >"$GH_ARGS"
printf '[]\n' >"$PRS"
write_fake_gh "$GH_BIN" "$PRS" "$GH_ARGS"
TMPDIR_CASE="$CASE/tmpdir"
mkdir -p "$TMPDIR_CASE"

# malformed gh output (exit 0): pr_error, no PR info, descriptions still work
JSON="$CASE/malformed.json"
EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo" FAKE_GH_MALFORMED=1 TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/malformed.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/malformed.err"
expect_eq 'malformed gh output: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'malformed gh output: JSON is still valid with pr_error set' "$JSON"
expect_substr 'malformed gh output: pr_error says the JSON could not be parsed' "$(bl_get field "$JSON" pr_error)" 'cannot parse gh pr list JSON'
expect_eq 'malformed gh output: no PR info is attached' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'malformed gh output: description file still works' 'Remote file description' "$(bl_ent "$JSON" remote rfile description)"
expect_eq 'malformed gh output: commit fallback still works' 'rplain commit' "$(bl_ent "$JSON" remote rplain description)"
expect_eq 'malformed gh output: local branches are still listed' 'loc' "$(bl_local_names "$JSON")"
expect_eq 'malformed gh output: remote_error stays empty' '' "$(bl_get field "$JSON" remote_error)"

# gh exits non-zero: pr_error, exit 0 (never fatal), descriptions still work
JSON="$CASE/failed.json"
EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo" FAKE_GH_FAIL=1 TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/failed.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/failed.err"
expect_eq 'failed gh call: --branch-list --json still exits 0' 0 "$rc"
expect_bl_valid 'failed gh call: JSON is still valid with pr_error set' "$JSON"
expect_substr 'failed gh call: pr_error names the gh failure' "$(bl_get field "$JSON" pr_error)" 'gh pr list failed'
expect_eq 'failed gh call: no PR info is attached' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'failed gh call: description file still works' 'Remote file description' "$(bl_ent "$JSON" remote rfile description)"
expect_eq 'failed gh call: local branches are still listed' 'loc' "$(bl_local_names "$JSON")"

# gh missing: GitHub CLI not found note, exit 0
JSON="$CASE/missing-gh.json"
EXTRA_ENV=(M2TW_GH_CMD="$CASE/no-such-gh" M2TW_PR_REPO_SLUG="owner/repo" TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/missing-gh.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/missing-gh.err"
expect_eq 'missing gh: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'missing gh: JSON is valid with pr_error set' "$JSON"
expect_substr 'missing gh: pr_error says the GitHub CLI was not found' "$(bl_get field "$JSON" pr_error)" 'GitHub CLI not found'
expect_eq 'missing gh: no PR info is attached' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'missing gh: description file still works' 'Remote file description' "$(bl_ent "$JSON" remote rfile description)"

# gh returns no output: pr_error, exit 0
JSON="$CASE/empty-gh.json"
EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo" FAKE_GH_EMPTY=1 TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/empty-gh.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/empty-gh.err"
expect_eq 'empty gh output: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'empty gh output: JSON is valid with pr_error set' "$JSON"
expect_substr 'empty gh output: pr_error says gh produced no output' "$(bl_get field "$JSON" pr_error)" 'gh pr list produced no output'
expect_eq 'empty gh output: no PR info is attached' '' "$(bl_ent "$JSON" remote rfile pr.number)"

# local-path remote with no M2TW_PR_REPO_SLUG: no PR lookup at all
: >"$GH_ARGS"
JSON="$CASE/no-slug.json"
EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/no-slug.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/no-slug.err"
expect_eq 'no slug: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'no slug: JSON is valid with an empty pr_error' "$JSON"
expect_eq 'no slug: pr_error is empty' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'no slug: no PR info is attached' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'no slug: gh is never called' 0 "$(wc -l <"$GH_ARGS" 2>/dev/null || echo 0)"

# slug set + valid empty PR list: one gh call, pr_error empty, pr null
: >"$GH_ARGS"
JSON="$CASE/empty-list.json"
EXTRA_ENV=(M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo" TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/empty-list.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/empty-list.err"
expect_eq 'empty PR list: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'empty PR list: JSON is valid' "$JSON"
expect_eq 'empty PR list: pr_error is empty' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'empty PR list: no PR info is attached' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'empty PR list: gh is called once' 1 "$(wc -l <"$GH_ARGS" 2>/dev/null || echo 0)"
expect_eq 'empty PR list: gh args still use the slug' "$expected_gh" "$(cat "$GH_ARGS" 2>/dev/null)"
expect_eq 'PR error cases leave no temp cache behind' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

printf '\n--- v0.0030 branch descriptions: remote metadata failure ---\n'

# --- metadata fetch failure: graceful fallback to names+sha, notes/PR still work
new_remote_case desc-meta-failure
add_remote_branch rfile 2022 .github/branch-description.md 'Remote file description' 'rfile commit'
add_remote_branch rplain 2022 plain.txt 'x' 'rplain commit'
add_remote_branch rpr 2022 plain.txt 'x' 'rpr commit'
expect_ok 'fixture: desc-meta-failure local loc' run_l --create-branch loc --from 2022
expect_ok 'fixture: desc-meta-failure note for rplain' run_l --set-remote-branch-description rplain 'Meta note'
FAKEBIN="$CASE/fakebin"
mkdir -p "$FAKEBIN"
REAL_GIT=$(command -v git)
cat >"$FAKEBIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [ "\$a" = fetch ]; then
        printf 'fatal: simulated metadata fetch failure\n' >&2
        exit 128
    fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAKEBIN/git"
TMPDIR_CASE="$CASE/tmpdir"
mkdir -p "$TMPDIR_CASE"
REPO_URL="file://$REMOTE_BARE"
remote_before=$(remote_refs)
JSON="$CASE/meta-fail.json"
EXTRA_ENV=(PATH="$FAKEBIN:$PATH" TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/meta-fail.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/meta-fail.err"
expect_eq 'metadata fetch failure: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'metadata fetch failure: JSON is valid with the full schema' "$JSON"
expect_substr 'metadata fetch failure: remote_error names the failed metadata fetch' "$(bl_get field "$JSON" remote_error)" 'cannot fetch remote branch metadata'
expect_eq 'metadata fetch failure: pr_error is empty (no slug)' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'metadata fetch failure: local branches are still listed' 'loc' "$(bl_local_names "$JSON")"
expect_eq 'metadata fetch failure: local branch description still uses its commit subject' 'base commit on 2022' "$(bl_ent "$JSON" local loc description)"
expect_eq 'metadata fetch failure: local branch description source is commit' 'commit' "$(bl_ent "$JSON" local loc description_source)"
expect_eq 'metadata fetch failure: remote names come from the ls-remote fallback' "$(printf '2022\nbeta\nfeature\ngamma\nrfile\nrplain\nrpr')" "$(bl_remote_names "$JSON")"
expect_eq 'metadata fallback: remote subject is empty' '' "$(bl_ent "$JSON" remote rfile subject)"
expect_eq 'metadata fallback: remote author is empty' '' "$(bl_ent "$JSON" remote rfile author)"
expect_eq 'metadata fallback: remote date is empty' '' "$(bl_ent "$JSON" remote rfile date)"
commit_val=$(bl_ent "$JSON" remote rfile commit)
short_val=$(bl_ent "$JSON" remote rfile short)
if printf '%s' "$commit_val" | grep -Eq '^[0-9a-f]{40}$' && [ "$short_val" = "${commit_val:0:8}" ]; then
    pass 'metadata fallback: remote commit/short are still populated from ls-remote'
else
    fail "metadata fallback: remote commit/short are still populated from ls-remote (commit '$commit_val', short '$short_val')"
fi
expect_eq 'metadata fallback: remote description without metadata is empty' '' "$(bl_ent "$JSON" remote rfile description)"
expect_eq 'metadata fallback: remote description_source without metadata is empty' '' "$(bl_ent "$JSON" remote rfile description_source)"
expect_eq 'metadata fallback: remote description_file without metadata is empty' '' "$(bl_ent "$JSON" remote rfile description_file)"
expect_eq 'metadata fallback: remote pr is null' '' "$(bl_ent "$JSON" remote rfile pr.number)"
expect_eq 'metadata fallback: a remote note still wins' 'Meta note' "$(bl_ent "$JSON" remote rplain description)"
expect_eq 'metadata fallback: the remote note source is note' 'note' "$(bl_ent "$JSON" remote rplain description_source)"
expect_eq 'metadata failure leaves the remote unchanged' "$remote_before" "$(remote_refs)"
expect_eq 'metadata failure leaves no temp cache behind' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

EXTRA_ENV=(PATH="$FAKEBIN:$PATH" TMPDIR="$TMPDIR_CASE")
run_l --branch-list >"$CASE/meta-fail.txt" 2>"$CASE/meta-fail.txt.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/meta-fail.txt.err"
expect_eq 'metadata fetch failure: plain --branch-list exits 0' 0 "$rc"
expect_grep 'metadata failure: plain text shows the remote note' '^  rplain +[0-9a-f]{8}  Meta note$' "$CASE/meta-fail.txt"
expect_grep 'metadata failure: plain text falls back to (no description)' '^  rfile +[0-9a-f]{8}  [(]no description[)]$' "$CASE/meta-fail.txt"
expect_grep 'metadata failure: plain text still lists the local branch' '^  loc +[0-9a-f]{8}  base commit on 2022$' "$CASE/meta-fail.txt"
expect_grep_i 'metadata failure: plain text warns on stderr' 'warning' "$CASE/meta-fail.txt.err"

# PR info still works when remote metadata failed: a PR marker supplies the description
GH_BIN="$CASE/gh"
GH_ARGS="$CASE/gh-args.log"
PRS="$CASE/prs.json"
: >"$GH_ARGS"
cat >"$PRS" <<'JSON'
[
 {"number": 50, "title": "Meta fail PR title", "body": "Branch-Description: PR marker despite metadata failure", "headRefName": "rpr", "state": "OPEN", "isDraft": false, "url": "https://example.invalid/pr/50", "updatedAt": "2025-01-01T00:00:00Z"}
]
JSON
write_fake_gh "$GH_BIN" "$PRS" "$GH_ARGS"
JSON="$CASE/meta-fail-pr.json"
EXTRA_ENV=(PATH="$FAKEBIN:$PATH" TMPDIR="$TMPDIR_CASE" M2TW_GH_CMD="$GH_BIN" M2TW_PR_REPO_SLUG="owner/repo")
run_l --branch-list --json >"$JSON" 2>"$CASE/meta-fail-pr.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/meta-fail-pr.err"
expect_eq 'metadata fetch failure with PR info: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'metadata fetch failure with PR info: JSON is valid' "$JSON"
expect_eq 'metadata failure: PR info is still attached' '50' "$(bl_ent "$JSON" remote rpr pr.number)"
expect_eq 'metadata failure: PR marker still supplies the description' 'PR marker despite metadata failure' "$(bl_ent "$JSON" remote rpr description)"
expect_eq 'metadata failure: PR marker source is pr-marker' 'pr-marker' "$(bl_ent "$JSON" remote rpr description_source)"
expect_eq 'metadata failure: pr_error is empty when gh succeeds' '' "$(bl_get field "$JSON" pr_error)"
expect_substr 'metadata failure: remote_error is still reported' "$(bl_get field "$JSON" remote_error)" 'cannot fetch remote branch metadata'
expect_eq 'metadata failure with PR info leaves no temp cache behind' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

# file:// URL pointing at a missing repository: graceful, remote empty, exit 0
REPO_URL="file://$CASE/missing.git"
JSON="$CASE/missing-file-url.json"
EXTRA_ENV=(TMPDIR="$TMPDIR_CASE")
run_l --branch-list --json >"$JSON" 2>"$CASE/missing-file-url.err"
rc=$?
EXTRA_ENV=()
OUT="$CASE/missing-file-url.err"
expect_eq 'unreachable file:// remote: --branch-list --json exits 0' 0 "$rc"
expect_bl_valid 'unreachable file:// remote: JSON is valid' "$JSON"
expect_substr 'unreachable file:// remote: remote_error names the failed metadata fetch' "$(bl_get field "$JSON" remote_error)" 'cannot fetch remote branch metadata'
expect_eq 'unreachable file:// remote: remote list is empty' '' "$(bl_remote "$JSON")"
expect_eq 'unreachable file:// remote: local branches are still listed' 'loc' "$(bl_local_names "$JSON")"
expect_eq 'unreachable file:// remote: pr_error is empty (no slug)' '' "$(bl_get field "$JSON" pr_error)"
expect_eq 'unreachable file:// remote leaves no temp cache behind' '' "$(ls -A "$TMPDIR_CASE" 2>/dev/null)"

printf '\n--- v0.0030 branch descriptions: set/clear note modes ---\n'

# --- argument validation, missing local branch, lock, clear, origin/ strip ---
new_case desc-notes-cli
expect_rc 'set local description with an invalid name is refused' 2 run_l --set-branch-description 'bad..x' 'text'
expect_grep_fixed 'set local description invalid-name message' 'invalid branch name: bad..x' "$OUT"
expect_no_file 'set local description invalid name creates no branch repository' "$BR"
expect_no_file 'set local description invalid name creates no lock' "${BR}.lock"
expect_rc 'set remote description with an invalid name is refused' 2 run_l --set-remote-branch-description 'bad..x' 'text'
expect_grep_fixed 'set remote description invalid-name message' 'invalid branch name: bad..x' "$OUT"
expect_no_file 'set remote description invalid name creates no branch repository' "$BR"
expect_no_file 'set remote description invalid name creates no lock' "${BR}.lock"
expect_rc 'set local description without text is refused' 2 run_l --set-branch-description loc
expect_grep_fixed 'set local description without-text message' '--set-branch-description needs a branch name and description text' "$OUT"
expect_rc 'set remote description without text is refused' 2 run_l --set-remote-branch-description beta
expect_grep_fixed 'set remote description without-text message' '--set-remote-branch-description needs a remote branch name and description text' "$OUT"
expect_rc 'set local description without a name is refused' 2 run_l --set-branch-description
expect_grep_fixed 'set local description without-name message' '--set-branch-description needs a branch name and description text' "$OUT"
expect_rc 'set remote description without a name is refused' 2 run_l --set-remote-branch-description
expect_grep_fixed 'set remote description without-name message' '--set-remote-branch-description needs a remote branch name and description text' "$OUT"
expect_no_file 'set-description argument errors create no branch repository' "$BR"

run_l --set-branch-description nope 'text' >"$CASE/missing-local.log" 2>&1
rc=$?
OUT="$CASE/missing-local.log"
expect_eq 'set local description for a missing branch in a fresh workspace exits 2' 2 "$rc"
expect_grep_fixed 'missing local description says the branch does not exist' "local branch 'nope' does not exist in $BR" "$CASE/missing-local.log"
expect_grep_fixed 'missing local description hints at --create-branch' "Create it first: m2tw-latest-build --create-branch 'nope' --from BASE" "$CASE/missing-local.log"
expect_grep_fixed 'missing local description hints at --branch-list' 'List local branches with: m2tw-latest-build --branch-list' "$CASE/missing-local.log"
expect_no_file 'missing local description does not create a branch repository' "$BR"

expect_ok 'fixture: desc-notes-cli loc' run_l --create-branch loc --from 2022
expect_rc 'set local description for a missing branch (repo exists) exits 2' 2 run_l --set-branch-description nope 'text'
expect_grep_fixed 'missing local description with repo says the branch does not exist' "local branch 'nope' does not exist in $BR" "$OUT"

# clearing an unset note is a success
run_l --set-branch-description loc '' >"$CASE/clear-unset.log" 2>&1
rc=$?
OUT="$CASE/clear-unset.log"
expect_eq 'clearing an unset local note exits 0' 0 "$rc"
expect_grep_fixed 'clearing an unset local note prints the cleared line' "description cleared for local branch 'loc'" "$CASE/clear-unset.log"
if git -C "$BR" config --get branch.loc.description >/dev/null 2>&1; then
    fail 'clearing an unset local note leaves no config key'
else
    pass 'clearing an unset local note leaves no config key'
fi

run_l --set-branch-description loc 'Lock test note' >"$CASE/set-lock-note.log" 2>&1
rc=$?
OUT="$CASE/set-lock-note.log"
expect_eq 'set local note before the lock test exits 0' 0 "$rc"
expect_eq 'set local note stores the text under branch.<name>.description' 'Lock test note' "$(git -C "$BR" config --get branch.loc.description 2>/dev/null)"
refs_before=$(branch_refs)
remote_before=$(remote_refs)
exec 8>"${BR}.lock"
if flock -n 8; then
    run_l --set-branch-description loc 'Locked note' >"$CASE/lock-local.log" 2>&1
    rc=$?
    OUT="$CASE/lock-local.log"
    expect_eq 'set local description exits 75 while the branch-repository lock is held' 75 "$rc"
    expect_grep_i 'set local description busy-lock output explains the lock' 'lock|another local branch operation' "$CASE/lock-local.log"
    expect_eq 'locked set local description does not change the note' 'Lock test note' "$(git -C "$BR" config --get branch.loc.description 2>/dev/null)"

    run_l --set-remote-branch-description beta 'Locked remote note' >"$CASE/lock-remote.log" 2>&1
    rc=$?
    OUT="$CASE/lock-remote.log"
    expect_eq 'set remote description exits 75 while the branch-repository lock is held' 75 "$rc"
    expect_grep_i 'set remote description busy-lock output explains the lock' 'lock|another local branch operation' "$CASE/lock-remote.log"
    if git -C "$BR" config --get m2tw-remote.beta.description >/dev/null 2>&1; then
        fail 'locked set remote description does not store a note'
    else
        pass 'locked set remote description does not store a note'
    fi
else
    fail 'fixture: could not hold the branch-repository lock for set-description'
fi
exec 8>&-

run_l --set-branch-description loc '' >"$CASE/clear-local.log" 2>&1
rc=$?
OUT="$CASE/clear-local.log"
expect_eq 'clear local description exits 0' 0 "$rc"
expect_grep_fixed 'clear local description prints the cleared line' "description cleared for local branch 'loc'" "$CASE/clear-local.log"
if git -C "$BR" config --get branch.loc.description >/dev/null 2>&1; then
    fail 'clear local description removes the config key'
else
    pass 'clear local description removes the config key'
fi
expect_eq 'set/clear local notes do not change branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'set/clear local notes do not write to the remote' "$remote_before" "$(remote_refs)"

run_l --set-remote-branch-description beta 'Beta note' >"$CASE/set-remote.log" 2>&1
rc=$?
OUT="$CASE/set-remote.log"
expect_eq 'set remote description exits 0' 0 "$rc"
expect_grep_fixed 'set remote description prints the set line' "description set for remote branch 'beta'" "$CASE/set-remote.log"
expect_eq 'set remote description stores m2tw-remote.<name>.description' 'Beta note' "$(git -C "$BR" config --get m2tw-remote.beta.description 2>/dev/null)"
expect_eq 'set remote note creates no local branch' '' "$(branch_tip beta)"
run_l --set-remote-branch-description origin/feature 'Feature note' >"$CASE/set-remote-origin.log" 2>&1
rc=$?
OUT="$CASE/set-remote-origin.log"
expect_eq 'set remote description with origin/ prefix exits 0' 0 "$rc"
expect_grep_fixed 'set remote description with origin/ prints the stripped name' "description set for remote branch 'feature'" "$CASE/set-remote-origin.log"
expect_eq 'set remote description with origin/ stores under the stripped name' 'Feature note' "$(git -C "$BR" config --get m2tw-remote.feature.description 2>/dev/null)"
expect_eq 'set remote note creates no local branch for the origin/ name' '' "$(branch_tip feature)"
run_l --set-remote-branch-description beta '' >"$CASE/clear-remote.log" 2>&1
rc=$?
OUT="$CASE/clear-remote.log"
expect_eq 'clear remote description exits 0' 0 "$rc"
expect_grep_fixed 'clear remote description prints the cleared line' "description cleared for remote branch 'beta'" "$CASE/clear-remote.log"
if git -C "$BR" config --get m2tw-remote.beta.description >/dev/null 2>&1; then
    fail 'clear remote description removes the config key'
else
    pass 'clear remote description removes the config key'
fi
expect_eq 'set/clear remote notes do not change branch-repo refs' "$refs_before" "$(branch_refs)"
expect_eq 'set/clear remote notes do not write to the remote' "$remote_before" "$(remote_refs)"

# ===========================================================================
# 5. Build integration (fake pipeline, no network / VM / real build)
# ===========================================================================
printf '\n--- local branch build integration ---\n'

# --- local branch: build, mirror from the branch repo, --ref, origin-less --
new_case build-local
expect_ok 'fixture: create local loc' run_l --create-branch loc --from 2022
add_local_commit loc local.txt 'local branch content' 'local branch commit'
loc_tip=$(branch_tip loc)
up_before=$(upstream_refs)
: >"$PIPE_RECORD"
run_l --branch loc --no-wait >"$CASE/build.log" 2>&1
rc=$?
OUT="$CASE/build.log"
expect_eq 'local branch build (fake pipeline) exits 0' 0 "$rc"
expect_pipe_count 'local branch build runs the pipeline once' 1
expect_pipe_pair 'local build passes --source <local mirror>' 1 --source "$CL/m2tw-loc"
expect_pipe_pair 'local build passes --branch <local>' 1 --branch loc
expect_pipe_pair 'local build passes --ref <local>' 1 --ref loc
expect_eq 'local build mirror HEAD is the local branch tip' "$loc_tip" "$(git -C "$CL/m2tw-loc" rev-parse HEAD 2>/dev/null)"
expect_eq 'local build mirror contains the local-only file' 'local branch content' "$(git -C "$CL/m2tw-loc" show HEAD:local.txt 2>/dev/null)"
expect_eq 'local build mirror origin is M2TW_BRANCH_REPO' "$BR" "$(git -C "$CL/m2tw-loc" remote get-url origin 2>/dev/null)"
expect_grep 'local build log names the local branch' 'loc' "$CASE/build.log"
if git -C "$UP" show-ref --verify refs/heads/loc >/dev/null 2>&1; then
    fail 'origin has no branch named loc (local-only build)'
else
    pass 'origin has no branch named loc (local-only build)'
fi
expect_eq 'local branch build does not write to origin' "$up_before" "$(upstream_refs)"
expect_no_file 'local branch build leaves no .merge-worktree' "${BR}.merge-worktree"

# --- local branch with a completely unreachable remote ----------------------
new_case build-local-offline
expect_ok 'fixture: create offline-built loc' run_l --create-branch loc --from 2022
add_local_commit loc local.txt 'offline local content'
loc_tip=$(branch_tip loc)
REPO_URL="$CASE/no-such-remote"
: >"$PIPE_RECORD"
run_l --branch loc --no-wait >"$CASE/build-offline.log" 2>&1
rc=$?
OUT="$CASE/build-offline.log"
expect_eq 'local branch build succeeds with an unreachable remote' 0 "$rc"
expect_pipe_count 'offline local build runs the pipeline once' 1
expect_pipe_pair 'offline local build passes --source <local mirror>' 1 --source "$CL/m2tw-loc"
expect_pipe_pair 'offline local build passes --ref <local>' 1 --ref loc
expect_eq 'offline local build mirror HEAD is the local tip' "$loc_tip" "$(git -C "$CL/m2tw-loc" rev-parse HEAD 2>/dev/null)"
expect_eq 'offline local build mirror brings the local content' 'offline local content' "$(git -C "$CL/m2tw-loc" show HEAD:local.txt 2>/dev/null)"

# --- local --dry-run: prints --ref, does not run the pipeline ---------------
new_case build-local-dryrun
expect_ok 'fixture: create dry-run loc' run_l --create-branch loc --from 2022
add_local_commit loc local.txt 'dry-run local content'
loc_tip=$(branch_tip loc)
REPO_URL="$CASE/no-such-remote"
: >"$PIPE_RECORD"
run_l --branch loc --dry-run --no-wait >"$CASE/dryrun.log" 2>&1
rc=$?
OUT="$CASE/dryrun.log"
expect_eq 'local branch --dry-run exits 0 with an unreachable remote' 0 "$rc"
expect_grep_fixed 'local --dry-run prints the mirror source' "--source $CL/m2tw-loc" "$CASE/dryrun.log"
expect_grep_fixed 'local --dry-run prints --branch loc' '--branch loc' "$CASE/dryrun.log"
expect_grep_fixed 'local --dry-run prints --ref loc' '--ref loc' "$CASE/dryrun.log"
expect_pipe_count 'local --dry-run does not run the pipeline' 0
expect_eq 'local --dry-run mirror HEAD is the local tip' "$loc_tip" "$(git -C "$CL/m2tw-loc" rev-parse HEAD 2>/dev/null)"
expect_no_file 'local --dry-run leaves no .merge-worktree' "${BR}.merge-worktree"

# --- non-2022 remote branch also gets --ref --------------------------------
new_case build-remote-ref
: >"$PIPE_RECORD"
run_l --branch feature --dry-run --no-wait >"$CASE/dryrun-remote.log" 2>&1
rc=$?
OUT="$CASE/dryrun-remote.log"
expect_eq 'non-2022 remote branch --dry-run exits 0' 0 "$rc"
expect_grep_fixed 'non-2022 remote --dry-run prints the feature mirror' "--source $CL/m2tw-feature" "$CASE/dryrun-remote.log"
expect_grep_fixed 'non-2022 remote --dry-run prints --branch feature' '--branch feature' "$CASE/dryrun-remote.log"
expect_grep_fixed 'non-2022 remote --dry-run prints --ref feature' '--ref feature' "$CASE/dryrun-remote.log"
expect_pipe_count 'non-2022 remote --dry-run does not run the pipeline' 0

: >"$PIPE_RECORD"
up_before=$(upstream_refs)
run_l --branch feature --no-wait >"$CASE/build-remote.log" 2>&1
rc=$?
OUT="$CASE/build-remote.log"
expect_eq 'non-2022 remote branch build exits 0' 0 "$rc"
expect_pipe_count 'non-2022 remote branch build runs the pipeline once' 1
expect_pipe_pair 'non-2022 remote build passes --source <feature mirror>' 1 --source "$CL/m2tw-feature"
expect_pipe_pair 'non-2022 remote build passes --branch feature' 1 --branch feature
expect_pipe_pair 'non-2022 remote build passes --ref feature' 1 --ref feature
expect_eq 'non-2022 remote build mirror HEAD is the remote feature tip' "$(upstream_tip feature)" "$(git -C "$CL/m2tw-feature" rev-parse HEAD 2>/dev/null)"
expect_eq 'non-2022 remote branch build does not write to origin' "$up_before" "$(upstream_refs)"

# --- local branch wins over a same-named remote branch when building --------
new_case build-local-wins clone-upstream
expect_ok 'fixture: create local topic to build' run_l --create-branch topic --from 2022
add_local_commit topic local-topic.txt 'local topic build content' 'local topic commit'
local_topic=$(branch_tip topic)
add_upstream_branch topic 2022 remote-topic.txt 'remote topic build content' 'remote topic commit'
remote_topic=$(upstream_tip topic)
up_before=$(upstream_refs)
: >"$PIPE_RECORD"
run_l --branch topic --no-wait >"$CASE/build-wins.log" 2>&1
rc=$?
OUT="$CASE/build-wins.log"
expect_eq 'local branch build with a same-named remote branch exits 0' 0 "$rc"
expect_pipe_count 'local-wins build runs the pipeline once' 1
expect_pipe_pair 'local-wins build passes the local mirror' 1 --source "$CL/m2tw-topic"
expect_pipe_pair 'local-wins build passes --ref topic' 1 --ref topic
expect_eq 'local-wins build mirror HEAD is the local tip, not the remote tip' "$local_topic" "$(git -C "$CL/m2tw-topic" rev-parse HEAD 2>/dev/null)"
expect_eq 'local-wins build mirror contains the local content' 'local topic build content' "$(git -C "$CL/m2tw-topic" show HEAD:local-topic.txt 2>/dev/null)"
if git -C "$CL/m2tw-topic" cat-file -e HEAD:remote-topic.txt 2>/dev/null; then
    fail 'local-wins build mirror does not contain the remote-only content'
else
    pass 'local-wins build mirror does not contain the remote-only content'
fi
expect_eq 'local-wins build does not write to origin' "$up_before" "$(upstream_refs)"
expect_eq 'local-wins build leaves the remote topic at its own tip' "$remote_topic" "$(upstream_tip topic)"

# --- --branches accepts local branch names, mixed with remote branches ------
new_case build-local-multi
expect_ok 'fixture: create multi-build loc' run_l --create-branch loc --from 2022
add_local_commit loc local.txt 'multi local content'
loc_tip=$(branch_tip loc)
up_before=$(upstream_refs)
: >"$PIPE_RECORD"
run_l --branches "loc beta" --no-wait >"$CASE/build-multi.log" 2>&1
rc=$?
OUT="$CASE/build-multi.log"
expect_eq '--branches with a local and a remote branch exits 0' 0 "$rc"
expect_pipe_count '--branches builds both branches' 2
expect_pipe_pair 'multi-build call 1 uses the local mirror for loc' 1 --source "$CL/m2tw-loc"
expect_pipe_pair 'multi-build call 1 passes --branch loc' 1 --branch loc
expect_pipe_pair 'multi-build call 1 passes --ref loc' 1 --ref loc
expect_pipe_pair 'multi-build call 2 uses the remote mirror for beta' 2 --source "$CL/m2tw-beta"
expect_pipe_pair 'multi-build call 2 passes --branch beta' 2 --branch beta
expect_pipe_pair 'multi-build call 2 passes --ref beta' 2 --ref beta
expect_eq 'multi-build local mirror HEAD is the local tip' "$loc_tip" "$(git -C "$CL/m2tw-loc" rev-parse HEAD 2>/dev/null)"
expect_eq 'multi-build remote mirror HEAD is the remote beta tip' "$(upstream_tip beta)" "$(git -C "$CL/m2tw-beta" rev-parse HEAD 2>/dev/null)"
expect_grep 'multi-build summary counts both branches built' 'built 2, up-to-date 0' "$CASE/build-multi.log"
expect_eq 'multi-build does not write to origin' "$up_before" "$(upstream_refs)"

# --- non-bare M2TW_BRANCH_REPO: local branches are ignored with a warning ----
new_case non-bare-branch-repo
git init -q "$BR" >"$OUT" 2>&1
if [ -d "$BR/.git" ]; then
    pass 'fixture: non-bare branch-repo directory'
else
    fail 'fixture: non-bare branch-repo directory'
fi
run_l --branch 2022 --status --no-wait >"$CASE/nonbare-status.log" 2>&1
rc=$?
OUT="$CASE/nonbare-status.log"
expect_eq 'non-bare M2TW_BRANCH_REPO: remote --status still exits 0' 0 "$rc"
expect_grep_fixed 'non-bare M2TW_BRANCH_REPO: --status warns local branches are ignored' 'local branches are ignored in this run' "$CASE/nonbare-status.log"
expect_grep_fixed 'non-bare M2TW_BRANCH_REPO: --status warning names the setting' 'M2TW_BRANCH_REPO' "$CASE/nonbare-status.log"
: >"$PIPE_RECORD"
run_l --branch 2022 --no-wait >"$CASE/nonbare-build.log" 2>&1
rc=$?
OUT="$CASE/nonbare-build.log"
expect_eq 'non-bare M2TW_BRANCH_REPO: remote build still exits 0' 0 "$rc"
expect_grep_fixed 'non-bare M2TW_BRANCH_REPO: build warns local branches are ignored' 'local branches are ignored in this run' "$CASE/nonbare-build.log"
expect_pipe_count 'non-bare M2TW_BRANCH_REPO: build still runs the pipeline once' 1
expect_pipe_pair 'non-bare M2TW_BRANCH_REPO: build still passes --ref 2022' 1 --ref 2022

# --- local --status needs no remote and no mirror ---------------------------
new_case status-local
expect_ok 'fixture: create status loc' run_l --create-branch loc --from 2022
add_local_commit loc local.txt 'status local content'
loc_tip=$(branch_tip loc)
REPO_URL="$CASE/no-such-remote"
run_l --branch loc --status --no-wait >"$CASE/status.log" 2>&1
rc=$?
OUT="$CASE/status.log"
expect_eq 'local branch --status exits 0 with an unreachable remote' 0 "$rc"
expect_grep_fixed 'local --status prints the local-only status header' 'status for local branch loc (nothing was built; no GitHub lookup needed):' "$CASE/status.log"
expect_no_grep 'local --status does not print the remote GitHub-check header' 'GitHub check for branch' "$CASE/status.log"
expect_grep_fixed 'local --status reports the local tip' "${loc_tip:0:12}" "$CASE/status.log"
expect_grep 'local --status names the branch' 'loc' "$CASE/status.log"
expect_no_file 'local --status does not create a mirror' "$CL/m2tw-loc"
expect_no_file 'local --status leaves no .merge-worktree' "${BR}.merge-worktree"

# --- remote --status keeps the GitHub-check header ---------------------------
new_case status-remote
run_l --branch 2022 --status --no-wait >"$CASE/status-remote.log" 2>&1
rc=$?
OUT="$CASE/status-remote.log"
expect_eq 'remote --status still exits 0' 0 "$rc"
expect_grep_fixed 'remote --status keeps the GitHub check header' 'GitHub check for branch 2022' "$CASE/status-remote.log"
expect_no_grep 'remote --status does not use the local-status header' 'status for local branch' "$CASE/status-remote.log"
expect_no_file 'remote --status does not create a mirror' "$CL/m2tw-2022"

# --- local --check-github: reachable origin OK, unreachable origin exit 4 ---
new_case check-github-local
expect_ok 'fixture: create check-github loc' run_l --create-branch loc --from 2022
add_local_commit loc local.txt 'check local content'
loc_tip=$(branch_tip loc)
if git -C "$UP" show-ref --verify refs/heads/loc >/dev/null 2>&1; then
    fail 'fixture: origin has no loc branch before --check-github'
else
    pass 'fixture: origin has no loc branch before --check-github'
fi
run_l --branch loc --check-github >"$CASE/check-ok.log" 2>&1
rc=$?
OUT="$CASE/check-ok.log"
expect_eq 'local --check-github exits 0 when the origin is reachable' 0 "$rc"
expect_grep_i 'local --check-github reports a local branch' 'local branch' "$CASE/check-ok.log"
expect_grep_fixed 'local --check-github shows the local tip' "${loc_tip:0:8}" "$CASE/check-ok.log"
expect_grep 'local --check-github reports success' 'GITHUB ACCESS OK' "$CASE/check-ok.log"
expect_grep 'local --check-github confirms the remote is reachable' 'remote repository reachable' "$CASE/check-ok.log"
expect_no_grep 'local --check-github does not look for a remote branch' 'NOT FOUND in ' "$CASE/check-ok.log"

REPO_URL="$CASE/no-such-remote"
run_l --branch loc --check-github >"$CASE/check-fail.log" 2>&1
rc=$?
OUT="$CASE/check-fail.log"
expect_eq 'local --check-github exits 4 when the origin is unreachable' 4 "$rc"
expect_grep 'local --check-github reports failure' 'GITHUB ACCESS FAILED' "$CASE/check-fail.log"
expect_grep_i 'local --check-github still reports the local branch on failure' 'local branch' "$CASE/check-fail.log"
expect_grep 'local --check-github reports the remote reachability failure' 'remote repository FAILED' "$CASE/check-fail.log"

# ===========================================================================
# 6. summary
# ===========================================================================
printf '\n--- summary ---\n'
printf 'passed: %d, failed: %d\n' "$PASS" "$FAIL"
if [ "$FAIL" -ne 0 ]; then
    printf 'FAILED: %d check(s) failed\n' "$FAIL"
    exit 1
fi
printf 'all branch tests passed\n'
exit 0
