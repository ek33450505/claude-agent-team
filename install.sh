#!/bin/bash
# CAST Installer
# Copies agents, commands, skills, scripts, and rules to ~/.claude/
set -euo pipefail

# Resolve script directory early — needed by dirty-tree guard and path setup below.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Dirty-tree guard: refuse to overwrite uncommitted edits in paths install.sh touches.
# Set CAST_INSTALL_FORCE=1 to bypass (for CI / test harnesses that manage their own git state).
# GUARD_PATHS is the single source of truth: every repo path install.sh deploys from.
# Keep it in sync with the deploy map below (an unguarded deploy source lets an uncommitted
# loosening of an enforcement file ship on the next reinstall). Missing paths are harmless
# to git status. bash 3.2-safe: plain indexed array, no declare -A / mapfile.
GUARD_PATHS=(
  agents/ commands/ skills/ rules-core/ scripts/ bin/ config/ managed-settings.d/
  macos/ tools/justfile cast/ VERSION .githooks/ skills-personal/ managed-settings-personal/ rules-personal/
)
if [[ "${CAST_INSTALL_FORCE:-0}" != "1" ]]; then
  # One status call both detects and lists: tracked changes (staged or not) plus untracked
  # files. --untracked-files=all defeats status.showUntrackedFiles=no and lists files, not
  # collapsed directories. Fail closed (with a message) if git cannot answer, e.g. outside a
  # work tree or on a dubious-ownership checkout — never skip the guard silently.
  if ! DIRTY_FILES="$(git -C "$SCRIPT_DIR" status --porcelain --untracked-files=all -- "${GUARD_PATHS[@]}" 2>/dev/null)"; then
    echo "ERROR: install.sh aborted — cannot verify the working tree is clean: $SCRIPT_DIR is not a usable git work tree." >&2
    echo "Run install.sh from a git checkout of claude-agent-team (or set CAST_INSTALL_FORCE=1 to bypass)." >&2
    exit 1
  fi
  if [[ -n "$DIRTY_FILES" ]]; then
    echo "ERROR: install.sh aborted — uncommitted changes in install-managed paths:" >&2
    echo "$DIRTY_FILES" >&2
    echo "Commit or remove these changes before running install.sh (or set CAST_INSTALL_FORCE=1 to bypass)." >&2
    exit 1
  fi
fi

# --- Colors ---
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m'

info()    { printf "${CYAN}%s${NC}\n" "$1"; }
success() { printf "${GREEN}%s${NC}\n" "$1"; }
warn()    { printf "${YELLOW}%s${NC}\n" "$1"; }
error()   { printf "${RED}%s${NC}\n" "$1"; }

# --- Flags ---
INSTALL_PERSONAL=false
for arg in "$@"; do
    case "$arg" in
        --personal) INSTALL_PERSONAL=true ;;
    esac
done

# --- Paths ---
CLAUDE_DIR="$HOME/.claude"
BACKUP_DIR="$CLAUDE_DIR/backups/$(date +%Y%m%d-%H%M%S)"

# Counters
AGENT_COUNT=0
CMD_COUNT=0
SKILL_COUNT=0

# --- Pre-flight ---
if ! command -v claude >/dev/null 2>&1; then
    warn "Warning: 'claude' CLI not found in PATH."
fi

if ! command -v bats >/dev/null 2>&1; then
    warn "Warning: 'bats' test framework not found in PATH."
    warn "  Only needed to run CAST's own tests. Needs bats-core >= 1.10: brew install bats-core (macOS) or npm install -g bats (Debian/Ubuntu)."
fi

CAST_VERSION="$(cat "$SCRIPT_DIR/VERSION" 2>/dev/null || echo "unknown")"
printf "\n${BOLD}CAST Installer (v${CAST_VERSION})${NC}\n\n"

# --- Compile gate: every script must compile BEFORE anything is deployed ---
# scripts/cast-pretool-dispatch.py loads the guard modules (cast-git-guard.py,
# cast-command-guard.py, cast-egress-sentinel.py, cast-lint-workflow-stage-models.py)
# at hook time; a module that fails to load silently disables its guard. Catch that here,
# before the first write into $CLAUDE_DIR (backups, mkdirs, copies), so a failed compile
# leaves ~/.claude untouched. No CAST_INSTALL_FORCE bypass.
# Compile is done IN MEMORY (compile(), not py_compile) so no __pycache__/.pyc lands in the
# repo — an untracked file there would trip the next install's clean-tree guard.
# `-I` is mandatory: cwd must not be on sys.path (planted json.py hijack class).
# Fail CLOSED everywhere: an empty or unlistable file set must abort, never skip the gate.

# Neutralise repo-controlled names/exception text before echoing to a terminal: every byte that
# is not printable ASCII (control chars, DEL, UTF-8 C1 and bidi-override sequences, ...) -> '?'.
_cast_clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?'; }

if ! command -v python3 >/dev/null 2>&1; then
    error "ERROR: install.sh aborted — python3 not found in PATH (CAST hooks cannot run without it)."
    exit 1
fi

if ! command -v sqlite3 >/dev/null 2>&1; then
    error "ERROR: install.sh aborted — sqlite3 not found in PATH (cast.db cannot be initialised without it). Install it first (Debian/Ubuntu: apt-get install sqlite3)."
    exit 1
fi

# scripts/ must be a real directory: find does not descend into a symlinked root, so a
# missing/symlinked scripts/ would yield an empty file list and the gate would fail OPEN.
if [ ! -d "$SCRIPT_DIR/scripts" ] || [ -L "$SCRIPT_DIR/scripts" ]; then
    error "ERROR: install.sh aborted — scripts/ is missing or is a symlink; refusing to deploy hook scripts from it."
    exit 1
fi

# Refuse non-regular entries (symlink/FIFO/socket/device) under scripts/: the deploy loop's
# `cp` follows symlinks, so a symlinked .py would ship content this gate never compiled, and
# a device/FIFO (e.g. -> /dev/zero) would make the copy unbounded. Nothing legitimate is there.
if ! _py_nonreg="$(find "$SCRIPT_DIR/scripts" ! -type f ! -type d -print 2>/dev/null)"; then
    error "ERROR: install.sh aborted — could not scan scripts/ for non-regular files (find failed)."
    exit 1
fi
if [ -n "$_py_nonreg" ]; then
    _py_nl=$'\n'
    _py_nonreg="${_py_nonreg%%"$_py_nl"*}"
    error "ERROR: install.sh aborted — scripts/ contains a non-regular entry (symlink/FIFO/socket/device): $(_cast_clean "${_py_nonreg#"$SCRIPT_DIR"/}"). Replace it with a regular file."
    exit 1
fi

# Top-level scripts/ names must be canonical lowercase `.py` / `.py.template`. The deploy loop
# copies every top-level scripts/* and macOS APFS is case-insensitive: a committed `x.PY` would
# overwrite a live `~/.claude/scripts/x.py` with content this gate never compiled (or collide
# with a tracked `x.py` on checkout). Reject any case-variant before anything is written.
if ! _py_case="$(find "$SCRIPT_DIR/scripts" -maxdepth 1 \( -iname '*.py' -o -iname '*.py.template' \) ! -name '*.py' ! -name '*.py.template' -print 2>/dev/null)"; then
    error "ERROR: install.sh aborted — could not scan scripts/ for non-canonical Python file names (find failed)."
    exit 1
fi
if [ -n "$_py_case" ]; then
    _py_nl=$'\n'
    _py_case="${_py_case%%"$_py_nl"*}"
    error "ERROR: install.sh aborted — scripts/ has a non-canonical Python file name (must be lowercase .py / .py.template; a case-insensitive filesystem lets it overwrite a deployed script ungated): $(_cast_clean "${_py_case#"$SCRIPT_DIR"/}")"
    exit 1
fi

# Two top-level scripts/ names that differ only in case (`foo.sh` + `Foo.sh`, both committable
# on a case-sensitive FS) silently overwrite each other on case-insensitive APFS: the deploy loop
# ships whichever copies last and the integrity manifest records that winner. Reject before
# anything is written. bash-3.2 safe (no mapfile / ${x,,} / assoc arrays); the find rc is
# captured on its own so a pipe can never hide a scan failure (fail closed).
# The fold is done in python3 (already required by the compile gate below): APFS folds
# NON-ASCII case too (CAFÉ.sh overwrites café.sh) and is normalization-insensitive (NFC vs NFD
# `é` collide), and a byte-based `tr` can do neither portably. Key = NFD(casefold(NFD(name))).
# Names are listed NUL-separated into a temp file so a newline in a name cannot split a key and
# so the find rc is never hidden by a pipe. python rc: 0 = clean, 3 = collision, else = failure.
if ! _sc_list="$(mktemp "${TMPDIR:-/tmp}/cast-install-sclist.XXXXXX")"; then
    error "ERROR: install.sh aborted — could not create a temp file for the case-collision gate."
    exit 1
fi
trap 'rm -f "$_sc_list"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
if ! find "$SCRIPT_DIR/scripts" -mindepth 1 -maxdepth 1 -print0 >"$_sc_list" 2>/dev/null; then
    error "ERROR: install.sh aborted — could not scan scripts/ for case-colliding file names (find failed)."
    exit 1
fi
_sc_rc=0
_sc_dup="$(python3 -I -c 'import sys, unicodedata
seen = {}
for raw in open(sys.argv[1], "rb").read().split(b"\0"):
    if not raw:
        continue
    base = raw.rsplit(b"/", 1)[-1]
    n = unicodedata.normalize("NFD", base.decode("utf-8", "surrogateescape"))
    key = unicodedata.normalize("NFD", n.casefold())
    if key in seen:
        sys.stdout.buffer.write(seen[key] + b"\037" + base)
        sys.exit(3)
    seen[key] = base' "$_sc_list" 2>/dev/null)" || _sc_rc=$?
rm -f "$_sc_list"
trap - EXIT INT TERM HUP
if [ "$_sc_rc" -eq 3 ]; then
    _sc_sep=$'\037'
    error "ERROR: install.sh aborted — scripts/ has two names differing only in case or Unicode normalization (a case-insensitive filesystem lets one overwrite the other at deploy): scripts/$(_cast_clean "${_sc_dup%%"$_sc_sep"*}") and scripts/$(_cast_clean "${_sc_dup#*"$_sc_sep"}")"
    exit 1
elif [ "$_sc_rc" -ne 0 ]; then
    error "ERROR: install.sh aborted — could not check scripts/ for case-colliding file names (python3 failed)."
    exit 1
fi

# List every file the deploy loop would ship as a Python script. *.py.template is included:
# the deploy loop strips `.template`, so x.py.template ships as x.py. -iname so a case-variant
# in a subdirectory is still compiled.
if ! _py_list="$(mktemp "${TMPDIR:-/tmp}/cast-install-pylist.XXXXXX")"; then
    error "ERROR: install.sh aborted — could not create a temp file for the compile gate."
    exit 1
fi
# Remove the list file on any exit path, including signals (the signal traps must exit: a
# trap that merely returns would make the installer uninterruptible here).
trap 'rm -f "$_py_list"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
if ! find "$SCRIPT_DIR/scripts" -type f \( -iname '*.py' -o -iname '*.py.template' \) -print0 >"$_py_list" 2>/dev/null; then
    rm -f "$_py_list"
    error "ERROR: install.sh aborted — could not list scripts/*.py (find failed)."
    exit 1
fi
PY_COMPILE_FILES=()
while IFS= read -r -d '' _py_file; do
    PY_COMPILE_FILES+=("$_py_file")
done <"$_py_list"
rm -f "$_py_list"
trap - EXIT INT TERM HUP
if [ "${#PY_COMPILE_FILES[@]}" -eq 0 ]; then
    error "ERROR: install.sh aborted — found no .py files under scripts/ (refusing to deploy without compiling the guard modules)."
    exit 1
fi

PY_COMPILE_INTERPS=("$(command -v python3)")
# macOS system python (3.9) may be what bare `python3` resolves to under a hook's PATH;
# 3.10+-only syntax would fail to load there. Check it too when it is a different binary.
# On Darwin without the Command Line Tools /usr/bin/python3 is a shim that fails AND can pop a
# GUI installer dialog; with no CLT there is no real 3.9 to load hooks under, so skip it.
if [ -x /usr/bin/python3 ] && { [ "$(uname -s)" != "Darwin" ] || xcode-select -p >/dev/null 2>&1; }; then
    _py_path_real="$(realpath "${PY_COMPILE_INTERPS[0]}" 2>/dev/null || echo "${PY_COMPILE_INTERPS[0]}")"
    _py_sys_real="$(realpath /usr/bin/python3 2>/dev/null || echo /usr/bin/python3)"
    if [ "$_py_path_real" != "$_py_sys_real" ]; then
        PY_COMPILE_INTERPS+=("/usr/bin/python3")
    fi
fi
for _py_interp in "${PY_COMPILE_INTERPS[@]}"; do
    # One interpreter process compiles every file; on the first failure it prints
    # "<file>\037<ExcType>: <msg>" to stdout and exits 1 so the failing file can be named.
    if ! _py_out="$("$_py_interp" -I -c 'import sys
for f in sys.argv[1:]:
    try:
        with open(f, "rb") as fh:
            compile(fh.read(), f, "exec")
    except Exception as e:
        sys.stdout.write("%s\037%s: %s\n" % (f, type(e).__name__, e))
        sys.exit(1)' "${PY_COMPILE_FILES[@]}" 2>&1)"; then
        _py_sep=$'\037'
        _py_bad="${_py_out%%"$_py_sep"*}"
        _py_msg="${_py_out#*"$_py_sep"}"
        if [ "$_py_bad" = "$_py_out" ]; then
            # Interpreter failed without naming a file (crash/startup error).
            _py_bad="(unknown file)"
            _py_msg="$(printf '%s\n' "$_py_out" | tail -n 1)"
        fi
        _py_msg="$(printf '%s\n' "$_py_msg" | tail -n 1)"
        error "ERROR: install.sh aborted — $(_cast_clean "${_py_bad#"$SCRIPT_DIR"/}") does not compile under $_py_interp (guard modules that fail to load disable their guard). Fix it before installing."
        printf '%s\n' "$(_cast_clean "$_py_msg")" >&2
        exit 1
    fi
done

# Shell syntax gate: every top-level scripts/*.sh is deployed and executed (hooks included); one
# that fails to parse disables whatever it guards. /bin/bash is bash 3.2 on macOS, the oldest
# parser we ship under, so prefer it. PARSE-LEVEL ONLY: `-n` does not catch bash-4 runtime
# constructs (e.g. mapfile, ${x,,}) that parse fine and fail when executed. -iname so a
# `.SH` variant is checked too. Fail CLOSED: an unlistable scripts/ aborts.
if [ -x /bin/bash ]; then _sh_interp=/bin/bash; else _sh_interp=bash; fi
if ! _sh_list="$(find "$SCRIPT_DIR/scripts" -maxdepth 1 -type f -iname '*.sh' -print 2>/dev/null)"; then
    error "ERROR: install.sh aborted — could not list scripts/*.sh (find failed)."
    exit 1
fi
while IFS= read -r _sh_file; do
    [ -n "$_sh_file" ] || continue
    if ! _sh_out="$("$_sh_interp" -n "$_sh_file" 2>&1)"; then
        _sh_out="$(printf '%s\n' "$_sh_out" | sed -n 1p)"
        error "ERROR: install.sh aborted — $(_cast_clean "${_sh_file#"$SCRIPT_DIR"/}") has a shell syntax error under $_sh_interp -n (a hook script that fails to parse disables its guard). Fix it before installing."
        printf '%s\n' "$(_cast_clean "$_sh_out")" >&2
        exit 1
    fi
done <<EOT
$_sh_list
EOT

# >>> cast-managed-onfailure-gate
# --- Managed-settings gate: a stale root-owned managed file must not cancel onFailure:block ---
# Claude Code resolves identical hook commands registered at several settings scopes by the
# HIGHEST scope's onFailure (probed 2026-10-12, CC 2.1.296: managed copy without onFailure +
# user copy with block => ALLOWED). The dispatcher's Bash-guard watchdogs were removed in favour
# of onFailure:block, so deploying the new dispatcher under a stale managed file reopens the
# 2026-10-06 padded-command git bypass. Abort BEFORE anything is written. Skipped ONLY for a
# BATS temp HOME: the .cast-test-home sentinel AND a temp-prefix $HOME (a dev mac's real
# /Library managed file must not trip BATS installs; an agent-planted sentinel under a real
# HOME does not skip it). The skip is never silent. Deliberately NOT skipped by CI /
# CLAUDE_SUBPROCESS / CAST_INSTALL_NO_LAUNCHCTL: a headless or agent install must not deploy
# the watchdog-free dispatcher over a stale managed file. CI runners have no managed file,
# so the gate passes there (absent => OK).
_cast_is_test_home() {
    local _h
    # Canonicalise first (resolves symlinks and ..): both checks run on the REAL path, so a
    # raw-string temp prefix cannot disguise a real HOME. macOS canonicalises /tmp and
    # /var/folders to /private/..., which the case patterns below already cover.
    _h="$(CDPATH='' cd -P -- "$HOME" 2>/dev/null && pwd -P)" || return 1
    [ -f "$_h/.cast-test-home" ] || return 1   # BATS temp-HOME sentinel
    case "$_h" in   # mirrors tests/helpers/setup.bash teardown guard (b)
        /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) return 0 ;;
    esac
    return 1
}

if _cast_is_test_home; then
    warn "managed-settings onFailure gate skipped (test HOME)"
elif ! _ms_out="$(python3 -I "$SCRIPT_DIR/scripts/cast-managed-settings-verify.py" --check-onfailure 2>&1)"; then
    printf '%s\n' "$_ms_out" | LC_ALL=C tr -c '[:print:]\n' '?' >&2
    error "ERROR: install.sh aborted — the root-owned managed settings are stale (or unreadable) and would CANCEL the guards' onFailure:block, reopening the padded-command git bypass."
    error "Update the root-owned managed file — commands below (if the verifier refuses to print them, fix the source checks it reports first), then re-run install.sh:"
    _ms_cmds="$(python3 -I "$SCRIPT_DIR/scripts/cast-managed-settings-verify.py" --print-install 2>&1)" || true
    printf '%s\n' "$_ms_cmds" | LC_ALL=C tr -c '[:print:]\n' '?' >&2
    exit 1
fi
# <<< cast-managed-onfailure-gate

# --- Backup existing dirs ---
backup_if_needed() {
    local dir="$1"
    local name="$2"
    if [ -d "$dir" ] && [ "$(ls -A "$dir" 2>/dev/null)" ]; then
        mkdir -p "$BACKUP_DIR"
        cp -R "$dir" "$BACKUP_DIR/$name"
        info "  Backed up $dir -> $BACKUP_DIR/$name"
    fi
}

backup_if_needed "$CLAUDE_DIR/agents" "agents"
backup_if_needed "$CLAUDE_DIR/commands" "commands"
backup_if_needed "$CLAUDE_DIR/skills" "skills"

# --- Create directories ---
mkdir -p "$CLAUDE_DIR/agents" "$CLAUDE_DIR/commands" "$CLAUDE_DIR/skills"
mkdir -p "$CLAUDE_DIR/briefings" "$CLAUDE_DIR/reports" "$CLAUDE_DIR/plans"
mkdir -p "$CLAUDE_DIR/agent-memory-local"
mkdir -p "$CLAUDE_DIR/rules"
mkdir -p "$CLAUDE_DIR/cast/events" "$CLAUDE_DIR/cast/state"
mkdir -p "$CLAUDE_DIR/cast/offline-queue"
mkdir -p "$CLAUDE_DIR/cast/reviews" "$CLAUDE_DIR/cast/artifacts"
mkdir -p "$CLAUDE_DIR/backups"
mkdir -p "$CLAUDE_DIR/agent-status"
mkdir -p "$CLAUDE_DIR/config"
mkdir -p "$CLAUDE_DIR/logs"
chmod 700 "$CLAUDE_DIR/logs" 2>/dev/null || true
mkdir -p "$CLAUDE_DIR/scripts"

# Hook-ownership sentinel: when present, the CAST plugin's hooks defer to install.sh
# (prevents double-firing when both install.sh and the plugin are active on one machine).
printf 'install.sh\n' > "$CLAUDE_DIR/config/cast-hook-owner"

# --- Install agents ---
info "Installing agents..."

# MANIFEST-BASED PRUNE: build the set of basenames this run will install so that
# retired CAST-managed agents are removed without ever touching hand-made agents
# that Ed keeps in ~/.claude/agents/ but that are NOT in this repo.
# Safety guarantee: only filenames that appear in a PREVIOUS cast-installed-agents.txt
# (written by a prior install) are candidates for pruning — files never tracked by
# that manifest are NEVER touched.
CAST_AGENT_MANIFEST="$CLAUDE_DIR/config/cast-installed-agents.txt"
NEW_MANIFEST_LINES=""

for agent_file in "$SCRIPT_DIR"/agents/core/*.md; do
    [ -f "$agent_file" ] || continue
    base="$(basename "$agent_file")"
    cp "$agent_file" "$CLAUDE_DIR/agents/$base"
    AGENT_COUNT=$((AGENT_COUNT + 1))
    NEW_MANIFEST_LINES="$NEW_MANIFEST_LINES$base
"
done

# Personal agent overlay (non-destructive — only adds files)
if [ "$INSTALL_PERSONAL" = true ] && [ -d "$SCRIPT_DIR/agents/personal" ]; then
    for agent_file in "$SCRIPT_DIR"/agents/personal/*.md; do
        [ -f "$agent_file" ] || continue
        base="$(basename "$agent_file")"
        cp "$agent_file" "$CLAUDE_DIR/agents/$base"
        AGENT_COUNT=$((AGENT_COUNT + 1))
        NEW_MANIFEST_LINES="$NEW_MANIFEST_LINES$base
"
    done
fi

# Prune agents that were CAST-managed (in old manifest) but no longer installed
# (retired from the roster). Never touches files absent from the old manifest.
if [ -f "$CAST_AGENT_MANIFEST" ]; then
    # Guard: CLAUDE_DIR must be non-empty or we refuse to rm anything
    : "${CLAUDE_DIR:?CLAUDE_DIR is unset — refusing agent prune}"
    while IFS= read -r old_base; do
        [ -n "$old_base" ] || continue
        old_base="$(basename "$old_base")"        # strip any path components — never rm outside agents/
        case "$old_base" in *.md) ;; *) continue ;; esac  # only ever prune .md agent files
        # Check if this basename is in the new installed set
        case "$NEW_MANIFEST_LINES" in
            *"$old_base"*) ;;  # still installed — keep
            *)
                target="$CLAUDE_DIR/agents/$old_base"
                if [ -f "$target" ]; then
                    rm -f "$target"
                    info "  Pruned retired agent: $old_base"
                fi
                ;;
        esac
    done < "$CAST_AGENT_MANIFEST"
fi

# Write the new manifest (overwrites previous; first run creates it)
printf '%s' "$NEW_MANIFEST_LINES" > "$CAST_AGENT_MANIFEST"

success "  $AGENT_COUNT agents installed"

# --- Install commands ---
info "Installing commands..."
for cmd_file in "$SCRIPT_DIR"/commands/*.md; do
    [ -f "$cmd_file" ] || continue
    base="$(basename "$cmd_file")"
    cp "$cmd_file" "$CLAUDE_DIR/commands/$base"
    CMD_COUNT=$((CMD_COUNT + 1))
done
success "  $CMD_COUNT commands installed"

# --- Install skills ---
info "Installing skills..."
for skill_dir in "$SCRIPT_DIR"/skills/*/; do
    [ -d "$skill_dir" ] || continue
    skill_name="$(basename "$skill_dir")"
    mkdir -p "$CLAUDE_DIR/skills/$skill_name"
    cp -R "$skill_dir"* "$CLAUDE_DIR/skills/$skill_name/"
    SKILL_COUNT=$((SKILL_COUNT + 1))
done
success "  $SKILL_COUNT skills installed"

# Personal skills overlay (non-destructive — only adds files not already present)
if [ "$INSTALL_PERSONAL" = true ] && [ -d "$SCRIPT_DIR/skills-personal" ]; then
    for skill_dir in "$SCRIPT_DIR"/skills-personal/*/; do
        [ -d "$skill_dir" ] || continue
        skill_name="$(basename "$skill_dir")"
        mkdir -p "$CLAUDE_DIR/skills/$skill_name"
        if [ -f "$CLAUDE_DIR/skills/$skill_name/SKILL.md" ]; then
            info "  Skipped (exists, personal): skills-personal/$skill_name"
        else
            cp -R "$skill_dir"* "$CLAUDE_DIR/skills/$skill_name/"
            success "  Installed (personal): skills-personal/$skill_name"
            SKILL_COUNT=$((SKILL_COUNT + 1))
        fi
    done
fi

# --- Install rules (skip if destination exists) ---
info "Installing rules..."
# Drift report: skip-if-exists means a merged rules-core/ fix never reaches an
# existing live file ("merge != delivered"). Report-only — install.sh NEVER
# overwrites here; remedy is `cast rules sync` (scripts/cast-rules-sync.sh).
# CORE bucket only: rules-core/*.md. *.md.template sources are TEMPLATE bucket —
# their live counterparts (dest_name drops .template) are user-specialized BY
# DESIGN and are deliberately never compared (would false-positive every run).
RULES_DRIFTED=""
RULES_DRIFT_COUNT=0
for rule_file in "$SCRIPT_DIR"/rules-core/*; do
    [ -f "$rule_file" ] || continue
    base="$(basename "$rule_file")"
    dest_name="${base%.template}"
    dest="$CLAUDE_DIR/rules/$dest_name"
    if [ -f "$dest" ]; then
        info "  Skipped (exists): $dest_name"
        case "$base" in
            *.md)
                if ! cmp -s "$rule_file" "$dest"; then
                    RULES_DRIFTED="$RULES_DRIFTED$dest_name
"
                    RULES_DRIFT_COUNT=$((RULES_DRIFT_COUNT + 1))
                fi
                ;;
        esac
    else
        cp "$rule_file" "$dest"
        success "  Installed: $dest_name"
    fi
done

if [ "$RULES_DRIFT_COUNT" -gt 0 ]; then
    warn "  WARNING: $RULES_DRIFT_COUNT core rule file(s) have drifted from the repo source (a merged fix never reached them):"
    while IFS= read -r drifted_name; do
        [ -n "$drifted_name" ] || continue
        warn "    - $drifted_name"
    done <<EOF
$RULES_DRIFTED
EOF
    warn "  Review with: cast rules sync   (apply with: cast rules sync --apply)"
fi

# Personal rules overlay (non-destructive — only adds files not already present)
if [ "$INSTALL_PERSONAL" = true ] && [ -d "$SCRIPT_DIR/rules-personal" ]; then
    for rule_file in "$SCRIPT_DIR"/rules-personal/*; do
        [ -f "$rule_file" ] || continue
        base="$(basename "$rule_file")"
        dest_name="${base%.template}"
        dest="$CLAUDE_DIR/rules/$dest_name"
        if [ -f "$dest" ]; then
            info "  Skipped (exists): $dest_name"
        else
            cp "$rule_file" "$dest"
            success "  Installed (personal): $dest_name"
        fi
    done
fi

# Personal managed-settings overlay (non-destructive — only adds files not already present)
# Contains maintainer-specific fragments (e.g. 12-otel.json for the local OTLP feed).
# Other users do NOT get these keys on a plain install.sh run.
if [ "$INSTALL_PERSONAL" = true ] && [ -d "$SCRIPT_DIR/managed-settings-personal" ]; then
    mkdir -p "$CLAUDE_DIR/managed-settings.d"
    for overlay_file in "$SCRIPT_DIR"/managed-settings-personal/*.json; do
        [ -f "$overlay_file" ] || continue
        base="$(basename "$overlay_file")"
        # Validate naming convention: NN-name.json (prevents unrelated files landing in managed-settings.d/)
        if ! [[ "$base" =~ ^[0-9][0-9]-.*\.json$ ]]; then
            warn "  Skipped non-conforming overlay: $base"
            continue
        fi
        dest="$CLAUDE_DIR/managed-settings.d/$base"
        if [ -f "$dest" ]; then
            info "  Skipped (exists): managed-settings-personal/$base"
        else
            cp "$overlay_file" "$dest"
            chmod 600 "$dest"
            success "  Installed (personal): managed-settings-personal/$base"
        fi
    done
fi

# --- Install rules-core (haiku-tier subset) ---
info "Installing rules-core (haiku-tier subset)..."
mkdir -p "$CLAUDE_DIR/rules-core"
# Curated slim subset loaded by haiku-tier agents (code-reviewer, commit, push, merge).
# Source: authoritative rules-core/ at repo root (stale nested rules/core/ removed in v7.5 Phase 6b).
for base in working-conventions.md shell.md agents.md; do
    src="$SCRIPT_DIR/rules-core/$base"
    if [ -f "$src" ]; then
        cp "$src" "$CLAUDE_DIR/rules-core/$base"
        success "  Synced: rules-core/$base"
    else
        info "  Missing source: rules-core/$base (skipped)"
    fi
done

# --- Install scripts (chmod +x) ---
info "Installing scripts..."
# Purge stale/forged bytecode caches so a clean install starts with none (python regenerates them; the
# health hook and cast doctor verify any .pyc against its source). Never deletes through a symlink.
for _pc_dir in "$CLAUDE_DIR/scripts/__pycache__" "$CLAUDE_DIR/scripts/migrations/__pycache__"; do
    if [ -L "$_pc_dir" ]; then
        error "ERROR: install.sh aborted — $_pc_dir is a symlink; refusing to purge through it. Remove the symlink and re-run."
        exit 1
    fi
    if [ -d "$_pc_dir" ]; then
        case "$_pc_dir" in
            "$CLAUDE_DIR"/scripts/__pycache__|"$CLAUDE_DIR"/scripts/migrations/__pycache__) rm -rf -- "$_pc_dir" ;;
        esac
    fi
done
unset _pc_dir
for script_file in "$SCRIPT_DIR"/scripts/*; do
    [ -e "$script_file" ] || [ -L "$script_file" ] || continue   # unmatched glob (literal scripts/*)
    [ -d "$script_file" ] && continue                            # subdirectories (migrations/ handled below)
    if [ ! -f "$script_file" ]; then   # dangling symlink / FIFO / socket: fail closed, never skip silently
        error "ERROR: install.sh aborted — scripts/ entry is not a regular file: $script_file"; exit 1
    fi
    base="$(basename "$script_file")"
    dest_name="${base%.template}"
    cp "$script_file" "$CLAUDE_DIR/scripts/$dest_name"
    chmod +x "$CLAUDE_DIR/scripts/$dest_name"
done
# Install migrations/ subdirectory (required by cast-migrate.py at runtime)
if [ -d "$SCRIPT_DIR/scripts/migrations" ]; then
    mkdir -p "$CLAUDE_DIR/scripts/migrations"
    for sql_file in "$SCRIPT_DIR"/scripts/migrations/*.sql; do
        [ -f "$sql_file" ] || continue
        cp "$sql_file" "$CLAUDE_DIR/scripts/migrations/"
    done
    success "  Migrations installed"
fi
# Purge EVERY bytecode cache of the scripts just deployed, including each interpreter's pycache_prefix
# location (macOS system python keeps caches under ~/Library/Caches/com.apple.python, which the
# directory purge above never touched). Done right after deploy so no hook can compile old source in
# between; afterwards any stale cache is unexpected and the integrity check alarms on it. The checker
# does the work (one path computation shared with verification), run by a trusted interpreter. A failure
# is a WARN, never an abort: the cache only costs a recompile.
_pg_py=""
for _pg_c in /usr/bin/python3 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
    if [ -x "$_pg_c" ]; then _pg_py="$_pg_c"; break; fi
done
[ -n "$_pg_py" ] || _pg_py="$(command -v python3 || true)"
if [ -n "$_pg_py" ] && [ -f "$CLAUDE_DIR/scripts/cast-install-integrity.py" ]; then
    if _pg_out="$("$_pg_py" -I "$CLAUDE_DIR/scripts/cast-install-integrity.py" --purge-caches --home "$HOME" 2>&1)"; then
        info "  Bytecode caches: $_pg_out"
    else
        warn "  Could not purge every bytecode cache ($(_cast_clean "$_pg_out")) — the integrity check may flag a stale cache; re-run install.sh after fixing"
    fi
fi
unset _pg_py _pg_c _pg_out
# Remove scripts deleted in v4.1 (native feature adoption)
rm -f "$CLAUDE_DIR/scripts/cast-route-install.sh"
# Remove scripts consolidated into write-guards.sh in v7.5 Phase 4
rm -f "$CLAUDE_DIR/scripts/cast-stat-claim-guard.sh" "$CLAUDE_DIR/scripts/cast-tilde-write-guard.sh" "$CLAUDE_DIR/scripts/cast-no-fake-success-guard.sh"
rm -f "$CLAUDE_DIR/scripts/cast-route-review.sh"
rm -f "$CLAUDE_DIR/scripts/cast-routing-feedback.sh"
rm -f "$CLAUDE_DIR/scripts/cast-mismatch-analyzer.sh"
rm -f "$CLAUDE_DIR/scripts/cast-security-guard.sh"
rm -f "$CLAUDE_DIR/scripts/cast-cost-tracker.sh"
# Remove dead scripts + settings-canonical retired in v7.5 Phase 6 (dead-surface sweep)
rm -f "$CLAUDE_DIR/scripts/cast-memory-backup.sh" "$CLAUDE_DIR/scripts/cast-db-migrate-v32.sh" "$CLAUDE_DIR/scripts/cast-ollama.sh"
rm -f "$CLAUDE_DIR/scripts/cast-proactive-intel.sh" "$CLAUDE_DIR/scripts/cast-weekly-tuner.sh" "$CLAUDE_DIR/scripts/cast-weekly-report.sh"
rm -f "$CLAUDE_DIR/scripts/cast-resume-watcher.sh" "$CLAUDE_DIR/scripts/cast-output-adapter.py" "$CLAUDE_DIR/scripts/cast-sync-check.sh"
rm -f "$CLAUDE_DIR/scripts/cast-session-status-cleanup.py" "$CLAUDE_DIR/scripts/cast-pre-compact-hook.sh" "$CLAUDE_DIR/scripts/pa-weather-prefetch.sh"
rm -f "$CLAUDE_DIR/config/settings-canonical.json"
# Remove dead scripts retired in v9 S5 dead-code purge (probe-confirmed unreferenced)
rm -f "$CLAUDE_DIR/scripts/cast-agent-stats.sh" "$CLAUDE_DIR/scripts/cast-backfill-schema-migrations.py" "$CLAUDE_DIR/scripts/cast-batch-status.sh"
rm -f "$CLAUDE_DIR/scripts/cast-ci-monitor.sh" "$CLAUDE_DIR/scripts/cast-code-ref-guard.sh" "$CLAUDE_DIR/scripts/cast-db-verify.py"
rm -f "$CLAUDE_DIR/scripts/cast-egress-hook.sh" "$CLAUDE_DIR/scripts/cast-fswatcher.sh" "$CLAUDE_DIR/scripts/cast-memory-backfill-verified.sh"
rm -f "$CLAUDE_DIR/scripts/cast-memory-dream-migration.py" "$CLAUDE_DIR/scripts/cast-memory-seed-procedural.py" "$CLAUDE_DIR/scripts/cast-rtk-install.sh"
rm -f "$CLAUDE_DIR/scripts/cast-seed-user-profile.sh" "$CLAUDE_DIR/scripts/cast-stack-inject.sh" "$CLAUDE_DIR/scripts/cast-sync.sh"
rm -f "$CLAUDE_DIR/config/fs-watchers.json.template"
# Remove dead scripts retired in v9 §5.1 dead-surface sweep
rm -f "$CLAUDE_DIR/scripts/cast-cron-summary.py" "$CLAUDE_DIR/scripts/cast-integrity-check.sh"
rm -f "$CLAUDE_DIR/scripts/cast-agent-run-log.py" "$CLAUDE_DIR/scripts/cast-parry-guard-monitor.sh"
# Remove dead scripts retired in v9 §5.1 Unit D (zero-live-use helpers)
rm -f "$CLAUDE_DIR/scripts/cast-plugin-install.sh" "$CLAUDE_DIR/scripts/cast-tmux-session.sh"
rm -f "$CLAUDE_DIR/scripts/sync-ecosystem-readme.sh" "$CLAUDE_DIR/scripts/cast-morning-briefing-sdk.py"
# Remove the session distiller and memory review TUI retired in v10.5.0
rm -f "$CLAUDE_DIR/scripts/cast-session-distiller.py" "$CLAUDE_DIR/scripts/cast-memory-review.sh"
# Remove scripts deleted from scripts/ in the 2026-07..11 sweeps (audit 2026-11-19)
rm -f "$CLAUDE_DIR/scripts/cast-board.sh" "$CLAUDE_DIR/scripts/cast-command-guard.sh" "$CLAUDE_DIR/scripts/cast-compat.sh"
rm -f "$CLAUDE_DIR/scripts/cast-cwdchanged-hook.sh" "$CLAUDE_DIR/scripts/cast-filechanged-hook.sh" "$CLAUDE_DIR/scripts/cast-headless-guard.sh"
rm -f "$CLAUDE_DIR/scripts/cast-instructions-loaded-hook.sh" "$CLAUDE_DIR/scripts/cast-post-compact-hook.sh" "$CLAUDE_DIR/scripts/cast-stats.sh"
# Remove the cast exec plan executor retired in v10.8.0 (never used; /orchestrate replaces it)
rm -f "$CLAUDE_DIR/scripts/cast-exec.sh"
# Remove commands/skills retired or renamed in v10.8.0 (/doctor -> /cast-doctor; zero-use and duplicate wrappers)
rm -f "$CLAUDE_DIR/commands/doctor.md" "$CLAUDE_DIR/commands/feature.md" "$CLAUDE_DIR/commands/secure.md" "$CLAUDE_DIR/commands/test.md"
rm -f "$CLAUDE_DIR/commands/laconic.md" "$CLAUDE_DIR/commands/merge.md" "$CLAUDE_DIR/commands/orchestrate.md" "$CLAUDE_DIR/commands/plan.md"
rm -rf "$CLAUDE_DIR/skills/careful-mode" "$CLAUDE_DIR/skills/freeze-mode" "$CLAUDE_DIR/skills/wizard" "$CLAUDE_DIR/skills/ship"
# Remove the row-total recost tool retired in v10.10.0; cast-rebuild-agent-cost.py replaces it
rm -f "$CLAUDE_DIR/scripts/cast-recost-agent-runs.py"
# Remove the auto-rule memory writer, retired v10.13.0
rm -f "$CLAUDE_DIR/scripts/cast-memory-escalation.sh"
# Remove the managed-agents shim, retired v10.13.0
rm -f "$CLAUDE_DIR/scripts/cast-managed-agent.sh"
# Remove the /plan skill, retired v10.13.0 (Claude Code's own /plan enters plan mode; the planner agent + /orchestrate remain)
rm -rf "$CLAUDE_DIR/skills/plan"
# v7.5 Phase 7: removed dead reference skills
rm -rf "$CLAUDE_DIR/skills/compact-discipline" "$CLAUDE_DIR/skills/thinking-budget"
# Remove config retired in v7.5 Phase 6b (config-rot sweep, #152)
rm -f "$CLAUDE_DIR/config/routing-table.json"
success "  Scripts installed (including cast_db.py)"

# --- Initialize cast.db ---
# Runs right after the scripts/ deploy and BEFORE settings/hooks are wired, so a failed init aborts
# before settings.json is regenerated. Fail closed: a broken cast.db must not end in "Installation
# complete!" rc=0 (G8 outsider test). scripts/ was just deployed, so a missing init script means a
# broken install. Any init failure is retried (init is idempotent) before aborting: the live cast.db
# is WAL-mode and hooks write it constantly, and init sets no busy_timeout, so a lock is the likely
# transient cause.
DB_INIT_SCRIPT="$CLAUDE_DIR/scripts/cast-db-init.sh"
if [ ! -f "$DB_INIT_SCRIPT" ]; then
    error "ERROR: install.sh aborted — cast.db init script missing after deploy ($DB_INIT_SCRIPT). Install is partial (stopped before settings, config, git hooks and the integrity manifest)."
    exit 1
fi
mkdir -p "$CLAUDE_DIR/logs"
if ! _db_init_err="$(mktemp "$CLAUDE_DIR/logs/cast-install-dbinit.XXXXXX")"; then
    error "ERROR: install.sh aborted — could not create a temp file for the cast.db init log."
    exit 1
fi
# Remove the log on any exit path, including signals (the signal traps must exit: a trap that
# merely returns would make the installer uninterruptible here).
trap 'rm -f "$_db_init_err"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
_db_init_ok=false
for _db_init_try in 1 2 3; do
    if bash "$DB_INIT_SCRIPT" 2>"$_db_init_err"; then
        _db_init_ok=true
        break
    fi
    if [ "$_db_init_try" -lt 3 ]; then sleep 2; fi
done
if [ "$_db_init_ok" = true ]; then
    success "  cast.db initialized"
else
    error "ERROR: install.sh aborted — cast.db initialization failed ($DB_INIT_SCRIPT) after 3 attempts. Install is partial (stopped before settings, config, git hooks and the integrity manifest). Fix the cause below, then re-run install.sh."
    tail -n 5 "$_db_init_err" | while IFS= read -r _db_init_line || [ -n "$_db_init_line" ]; do
        printf '  %s\n' "$(_cast_clean "$_db_init_line")"
    done
    exit 1
fi
rm -f "$_db_init_err"
trap - EXIT INT TERM HUP
unset _db_init_err _db_init_ok _db_init_try _db_init_line

# --- Install managed-settings.d fragments ---
# Policy: EVERY fragment shipped in the repo's managed-settings.d/ is CAST-owned: it is
# overwritten on reinstall so repo changes reach the machine (a differing live copy is
# backed up first). Earlier skip-if-exists handling let fixes silently miss installs
# (61-sandbox 2026-07-02, 12-ask 2026-10-03, 00-env 2026-11). Personal overrides go in a
# downstream-only fragment whose name is not in the repo and that sorts last, e.g.
# 90-personal-defaults.json (see docs/agents/AGENT-ROSTER.md "Personal override"); this
# loop only iterates repo files, so such fragments are never touched. Other per-user
# customisations belong in ~/.claude/settings.local.json (NOT ~/.claude/settings.json:
# cast-merge-settings.sh regenerates it from the fragments on every install).
info "Installing settings fragments..."
mkdir -p "$CLAUDE_DIR/managed-settings.d"
for fragment in "$SCRIPT_DIR"/managed-settings.d/*.json; do
    [ -f "$fragment" ] || continue
    base="$(basename "$fragment")"
    dest="$CLAUDE_DIR/managed-settings.d/$base"
    if [ -f "$dest" ] && ! cmp -s "$fragment" "$dest"; then
        mkdir -p "$BACKUP_DIR/managed-settings.d"
        cp "$dest" "$BACKUP_DIR/managed-settings.d/$base"
        # cp inherits the live file's mode (possibly 644); backups are 600 regardless.
        chmod 600 "$BACKUP_DIR/managed-settings.d/$base"
        warn "  Replaced (differed from repo): managed-settings.d/$base — prior copy backed up to $BACKUP_DIR/managed-settings.d/$base"
    fi
    cp "$fragment" "$dest"
    success "  Synced: managed-settings.d/$base"
done

# Retired fragment (v10.13.0): the loop above never deletes, so a live copy would keep
# merging hooks that point at deleted scripts. Exact name only; back up before removing.
retired_fragment="$CLAUDE_DIR/managed-settings.d/40-hooks-tasks.json"
if [ -L "$retired_fragment" ] && [ ! -e "$retired_fragment" ]; then
    # Dangling link: nothing to back up, and the merge would abort on it.
    rm -f "$retired_fragment"
    warn "  Removed dangling link: managed-settings.d/40-hooks-tasks.json"
elif [ -f "$retired_fragment" ]; then
    # cp follows a link (content is backed up); rm removes only the link, never its target.
    retired_bak="$BACKUP_DIR/managed-settings.d/40-hooks-tasks.json"
    if mkdir -p "$BACKUP_DIR/managed-settings.d" && cp "$retired_fragment" "$retired_bak" && chmod 600 "$retired_bak"; then
        rm -f "$retired_fragment"
        warn "  Removed retired fragment: managed-settings.d/40-hooks-tasks.json — backed up to $retired_bak"
    else
        warn "  Could not back up retired managed-settings.d/40-hooks-tasks.json; left in place. Delete it by hand and re-run install.sh."
    fi
elif [ -e "$retired_fragment" ]; then
    warn "  managed-settings.d/40-hooks-tasks.json is not a regular file; left in place."
fi

# Harden fragment permissions — fragments may contain tokens/paths; 644 is too open
chmod 600 "$CLAUDE_DIR"/managed-settings.d/*.json 2>/dev/null || true
# settings.local.json holds per-install secrets/overrides; tighten if present
[ -f "$CLAUDE_DIR/settings.local.json" ] && chmod 600 "$CLAUDE_DIR/settings.local.json" || true

# --- Regenerate ~/.claude/settings.json from fragments ---
if [ -x "$CLAUDE_DIR/scripts/cast-merge-settings.sh" ]; then
    # Capture first so the if sees the script's own status, then show every WARNING/ERROR
    # line plus the last line (normally "merged N fragments").
    merge_rc=0
    merge_out="$(bash "$CLAUDE_DIR/scripts/cast-merge-settings.sh" "$CLAUDE_DIR/settings.json" 2>&1)" || merge_rc=$?
    printf '%s\n' "$merge_out" | awk 'NR > 1 && prev ~ /WARNING|ERROR/ { print prev } { prev = $0 } END { print prev }'
    if [ "$merge_rc" -eq 0 ]; then
        success "  Settings merged from fragments → ~/.claude/settings.json"
    else
        warn "  Settings merge failed — settings.json may be stale. Run: bash ~/.claude/scripts/cast-merge-settings.sh"
    fi
fi

# Hook scripts retired in v10.13.0: plan-resume SessionStart (it never had anything to show) and
# the TaskCreated / TeammateIdle / TaskCompleted recorders. Runs after the merge so an abort or
# failure never leaves settings.json wired to a deleted script: delete only what it no longer names.
for retired_script in cast-plan-resume-hook.sh cast-task-created-hook.sh cast-teammate-idle-hook.sh cast-task-completed-hook.sh; do
    retired_path="$CLAUDE_DIR/scripts/$retired_script"
    [ -e "$retired_path" ] || [ -L "$retired_path" ] || continue
    wired_rc=1
    if [ -e "$CLAUDE_DIR/settings.json" ] || [ -L "$CLAUDE_DIR/settings.json" ]; then
        wired_rc=0
        grep -qF -- "$retired_script" "$CLAUDE_DIR/settings.json" || wired_rc=$?
    fi
    # grep: 1 = not mentioned; 0 = mentioned; anything else = unreadable, so keep.
    if [ "$wired_rc" -eq 1 ]; then
        rm -f "$retired_path"
    else
        warn "  Kept retired script $retired_script: ~/.claude/settings.json still mentions it (or could not be read). Remove that hook entry and re-run install.sh."
    fi
done

# --- Claude Code version floor (hook onFailure:"block" needs >= 2.1.295) — WARN only ---
CC_FLOOR_MSG="$(bash "$SCRIPT_DIR/scripts/cast-cc-version-floor.sh" 2>/dev/null || true)"
if [ -n "$CC_FLOOR_MSG" ]; then
    warn "  $CC_FLOOR_MSG"
fi

# --- Optional RTK check ---
info "Checking for RTK (optional token compression)..."
if command -v rtk >/dev/null 2>&1; then
    success "  rtk found: $(rtk --version 2>/dev/null || echo 'version unknown')"
else
    info "  rtk not installed (optional — install Rust and run: cargo install --git https://github.com/rtk-ai/rtk)"
fi

# --- Run migrations ---
MIGRATE_SCRIPT="$CLAUDE_DIR/scripts/cast-migrate.py"
if [ -f "$MIGRATE_SCRIPT" ]; then
    if python3 "$MIGRATE_SCRIPT" --confirm 2>/dev/null; then
        success "  Database migrations applied"
    else
        warn "  Database migrations failed — run: python3 ~/.claude/scripts/cast-migrate.py"
    fi
fi

# --- Install config/ (update if changed, backup on drift) ---
if [ -d "$SCRIPT_DIR/config" ]; then
    info "Installing config files..."
    for config_file in "$SCRIPT_DIR"/config/*; do
        [ -f "$config_file" ] || continue
        base="$(basename "$config_file")"
        dest="$CLAUDE_DIR/config/$base"
        if [ ! -f "$dest" ]; then
            cp "$config_file" "$dest"
            success "  Installed: $base"
        elif cmp -s "$config_file" "$dest"; then
            info "  Unchanged: $base"
        else
            # Find a non-conflicting backup name (dest.bak, dest.bak.1, ...)
            bak="$dest.bak"
            _i=1
            while [ -f "$bak" ]; do
                bak="$dest.bak.$_i"
                _i=$((_i + 1))
            done
            cp "$dest" "$bak"
            cp "$config_file" "$dest"
            case "$base" in
                *polic*)
                    # Enforcement config (policies.json / egress-policy.json): a silent
                    # downgrade of locally-hardened rules would violate honest-degradation.
                    warn "  [updated] ENFORCEMENT config/$base — prior version backed up to $bak; diff it against the new version in case you had local hardening"
                    ;;
                *)
                    info "  [updated] config/$base (backup: $bak)"
                    ;;
            esac
        fi
    done
fi

# --- Install tools/justfile -> ~/.config/just/justfile (overwrite, backup-or-abort) ---
# Unlike rules-core (skip-if-exists), this MUST overwrite an existing file: tools/justfile
# is the canonical source for CAST's cost/trend observability recipes, and a merged reader
# fix (e.g. migrating a recipe onto a rollup table) must actually reach the live file —
# "merge != delivered" bit us before with skip-if-exists rules (see reference memory).
# Back up any existing file first; if the backup itself cannot be written, ABORT this step
# and leave the existing file untouched (fail-closed, same convention as cast-migrate.py /
# cast-db-prune.py). Uses $HOME so it stays confined to the isolated temp HOME under tests,
# same as the config/ install step above.
if [ -f "$SCRIPT_DIR/tools/justfile" ]; then
    info "Installing observability justfile..."
    JUST_DIR="$HOME/.config/just"
    JUST_DEST="$JUST_DIR/justfile"
    mkdir -p "$JUST_DIR"
    if [ -L "$JUST_DEST" ]; then
        # `cp`/`mv` onto a symlinked destination write THROUGH it — a user who
        # symlinked ~/.config/just/justfile into e.g. a dotfiles repo would get
        # vendored content silently written into that repo file, outside
        # ~/.config/just/, with no warning. Fail closed (same convention as the
        # backup-failure branch below): warn loudly and leave it untouched.
        warn "  Skipped: ~/.config/just/justfile is a symlink -> $(readlink "$JUST_DEST") — leaving it untouched to avoid writing through it"
    elif [ -f "$JUST_DEST" ] && ! cmp -s "$SCRIPT_DIR/tools/justfile" "$JUST_DEST"; then
        # Find a non-conflicting, still-recognizably-timestamped backup name —
        # two different-content overwrites landing in the same second would
        # otherwise collide and silently lose the older backup.
        JUST_BAK_TS="$(date +%Y%m%d%H%M%S)"
        JUST_BAK="$JUST_DEST.bak.$JUST_BAK_TS"
        _just_bak_n=1
        while [ -e "$JUST_BAK" ]; do
            JUST_BAK="$JUST_DEST.bak.${JUST_BAK_TS}.$_just_bak_n"
            _just_bak_n=$((_just_bak_n + 1))
        done
        unset _just_bak_n
        if cp "$JUST_DEST" "$JUST_BAK"; then
            # Write atomically: cp to a temp file, then rename it into place, so a
            # failure mid-write (e.g. disk full) leaves the OLD file in place
            # rather than a truncated one. `mv` within the same directory is an
            # atomic rename; note it also REPLACES a destination symlink rather
            # than writing through it — but symlink destinations are already
            # routed to the branch above, so that distinction never triggers here.
            JUST_TMP="$JUST_DEST.tmp.$$"
            if cp "$SCRIPT_DIR/tools/justfile" "$JUST_TMP" && mv "$JUST_TMP" "$JUST_DEST"; then
                success "  [updated] ~/.config/just/justfile (backup: $JUST_BAK)"
            else
                rm -f "$JUST_TMP"
                error "  ERROR: failed to write $JUST_DEST — original content preserved (backup: $JUST_BAK)"
            fi
        else
            warn "  Skipped: could not back up existing $JUST_DEST — leaving it untouched"
        fi
    elif [ -f "$JUST_DEST" ]; then
        info "  Unchanged: ~/.config/just/justfile"
    else
        JUST_TMP="$JUST_DEST.tmp.$$"
        if cp "$SCRIPT_DIR/tools/justfile" "$JUST_TMP" && mv "$JUST_TMP" "$JUST_DEST"; then
            success "  Installed: ~/.config/just/justfile"
        else
            rm -f "$JUST_TMP"
            error "  ERROR: failed to write $JUST_DEST"
        fi
    fi
fi

# --- Install ccr (claude-code-router) local-routing config (skip-if-exists) ---
# First-class local cheap-mode (cast cheap) routes via ccr -> Ollama. Deploy a
# working CAST template only if the user has no ccr config yet; never clobber a
# user-customized router config (repair with: cast cheap config).
if [ -f "$SCRIPT_DIR/config/cast-ccr-config.json" ]; then
    CCR_DIR="$HOME/.claude-code-router"
    CCR_DEST="$CCR_DIR/config.json"
    if [ -f "$CCR_DEST" ]; then
        info "  Skipped (exists): ccr config ($CCR_DEST) — repair with: cast cheap config"
    else
        mkdir -p "$CCR_DIR"
        cp "$SCRIPT_DIR/config/cast-ccr-config.json" "$CCR_DEST"
        success "  Installed: ccr local-routing config -> $CCR_DEST"
    fi
fi

# --- Seed permission-rules.json ---
if [ -f "$SCRIPT_DIR/cast/permission-rules.json" ]; then
    mkdir -p "$CLAUDE_DIR/cast"
    if [ ! -f "$CLAUDE_DIR/cast/permission-rules.json" ]; then
        cp "$SCRIPT_DIR/cast/permission-rules.json" "$CLAUDE_DIR/cast/permission-rules.json"
        success "  Installed: cast/permission-rules.json"
    fi
fi

# --- Deploy producer-contract.json to cast/ (pipeline-health consumer) ---
if [ -f "$SCRIPT_DIR/config/producer-contract.json" ]; then
    mkdir -p "$CLAUDE_DIR/cast"
    cp "$SCRIPT_DIR/config/producer-contract.json" "$CLAUDE_DIR/cast/producer-contract.json"
    info "  Installed: cast/producer-contract.json"
fi

# --- Setup Python venv for TUI dashboard ---
info "Setting up Python venv..."
VENV_DIR="$CLAUDE_DIR/venv"
if [ ! -d "$VENV_DIR" ]; then
    if python3 -I -m venv "$VENV_DIR" 2>/dev/null; then
        success "  Created venv at $VENV_DIR"
    else
        warn "  Could not create venv — cast dash will use system Python"
    fi
fi
if [ -x "$VENV_DIR/bin/pip" ]; then
    if "$VENV_DIR/bin/pip" install textual --quiet 2>/dev/null; then
        success "  textual installed in venv"
    else
        warn "  Could not install textual — cast dash may not work"
    fi
fi

# --- Install cast CLI (symlink) ---
info "Installing cast CLI..."
LOCAL_BIN="${HOME}/.local/bin"
mkdir -p "$LOCAL_BIN"
CAST_BIN_SRC="$SCRIPT_DIR/bin/cast"
CAST_BIN_DEST="$LOCAL_BIN/cast"
if [ -f "$CAST_BIN_SRC" ]; then
    chmod +x "$CAST_BIN_SRC"
    rm -f "$CAST_BIN_DEST"
    ln -s "$CAST_BIN_SRC" "$CAST_BIN_DEST"
    success "  Symlinked bin/cast -> $CAST_BIN_DEST"
    # Guard: warn when the symlink source is an ephemeral path (temp clone scenario)
    _cast_src_ephemeral=0
    case "$SCRIPT_DIR" in
        /var/folders/* | /tmp/* | *-clone | *-clone/*)
            _cast_src_ephemeral=1 ;;
    esac
    if [[ "$_cast_src_ephemeral" -eq 0 && -n "${TMPDIR:-}" && "$SCRIPT_DIR" == "${TMPDIR%/}/"* ]]; then
        _cast_src_ephemeral=1
    fi
    if [[ "$_cast_src_ephemeral" -eq 1 ]]; then
        warn "  WARNING: cast symlink points into an ephemeral path ($SCRIPT_DIR) and will BREAK when the OS reaps it"
        warn "  Re-run install.sh from a PERMANENT clone (e.g. ~/Projects/...) so cast resolves to a stable checkout"
    fi
    unset _cast_src_ephemeral
    case ":$PATH:" in
        *":$LOCAL_BIN:"* | *":$LOCAL_BIN/:"*) ;;
        *) warn "  Note: $LOCAL_BIN is not in your PATH" ;;
    esac
fi

# --- Copy VERSION ---
cp "$SCRIPT_DIR/VERSION" "$CLAUDE_DIR/cast-version" 2>/dev/null || true

# --- Shell completions ---
if [ -f "$CAST_BIN_SRC" ]; then
    if bash "$CAST_BIN_SRC" install-completions 2>/dev/null; then
        success "  Shell completions installed"
    fi
fi

# --- Install launchd plist (macOS only) ---
if [[ "$(uname -s)" == "Darwin" ]]; then
    info "Installing launchd scheduler (macOS)..."
    LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
    mkdir -p "$LAUNCH_AGENTS_DIR"

    # launchd registers jobs into the per-USER gui/$uid domain — which $HOME does
    # NOT isolate. A `launchctl load` run under a BATS temp HOME (or any install
    # against a non-real HOME) leaks com.cast.* jobs into the REAL user's launchd,
    # where they outlive the temp dir and hijack the real daemon labels (2026-06-26:
    # one leaked test run displaced 11 live daemons). Guard: skip launchctl
    # registration under a test/CI/temp HOME. Plists are still written below, so the
    # install is otherwise complete.
    _cast_skip_launchctl() {
        [ -n "${CAST_INSTALL_NO_LAUNCHCTL:-}" ] && return 0
        [ -n "${CI:-}" ] && return 0
        [ -n "${CLAUDE_SUBPROCESS:-}" ] && return 0
        [ -f "$HOME/.cast-test-home" ] && return 0   # BATS temp-HOME sentinel
        case "$HOME" in
            /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) return 0 ;;
        esac
        return 1
    }

    # (Re)load a plist into the user launchd domain, honoring the test/CI guard.
    cast_launchctl_reload() {
        local plist="$1" label="$2"
        if _cast_skip_launchctl; then
            warn "  launchd registration skipped for $label (test/CI/temp HOME — plist written, not loaded)"
            return 0
        fi
        launchctl unload "$plist" 2>/dev/null || true
        if launchctl load "$plist" 2>/dev/null; then
            success "  Installed: $plist ($label)"
        else
            warn "  launchctl load failed for $plist — verify manually"
        fi
    }

    # Evict a plist from the user launchd domain, honoring the test/CI guard.
    cast_launchctl_unload() {
        _cast_skip_launchctl && return 0
        launchctl unload "$1" 2>/dev/null || true
    }

    # Install cast-backup.plist for daily snapshot
    if [ -f "$SCRIPT_DIR/macos/cast-backup.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.backup.plist"
        # Substitute the __HOME__ template token (launchd does not expand ${HOME} in plists).
        # Matches the convention in scripts/com.cast.daemon.plist.
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-backup.plist" > "$PLIST_DEST"

        cast_launchctl_reload "$PLIST_DEST" "com.cast.backup"
    fi

    # Install cast-memory-embed.plist for nightly embedding generation
    if [ -f "$SCRIPT_DIR/macos/cast-memory-embed.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.memory-embed.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-memory-embed.plist" > "$PLIST_DEST"

        cast_launchctl_reload "$PLIST_DEST" "com.cast.memory-embed"
    fi

    # Install cast-wipe-canary.plist — WatchPaths canary that captures forensic
    # evidence outside ~/.claude the instant the directory disappears.
    if [ -f "$SCRIPT_DIR/macos/cast-wipe-canary.plist" ]; then
        # Pillar-2: the invoked script must live OUTSIDE ~/.claude so it survives
        # the very wipe it is meant to detect.  Copy to the off-blast-radius bin
        # dir before registering the plist (script must exist when launchd fires).
        CANARY_BIN_DIR="$HOME/Library/Application Support/cast/bin"
        mkdir -p "$CANARY_BIN_DIR"
        cp "$CLAUDE_DIR/scripts/cast-wipe-canary.sh" "$CANARY_BIN_DIR/cast-wipe-canary.sh"
        chmod +x "$CANARY_BIN_DIR/cast-wipe-canary.sh"
        success "  Installed: $CANARY_BIN_DIR/cast-wipe-canary.sh (off-blast-radius canary script)"

        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.wipe-canary.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-wipe-canary.plist" > "$PLIST_DEST"

        cast_launchctl_reload "$PLIST_DEST" "com.cast.wipe-canary"
    fi

    # Install cast-log-compress.plist — daily runtime rotation (events/logs/legacy
    # backups) at 03:45. Replaces the orphaned, broken hand-installed log-compress.
    if [ -f "$SCRIPT_DIR/macos/cast-log-compress.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.log-compress.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-log-compress.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.log-compress"
    fi

    # Install cast-branch-groomer.plist — weekly (Sun 06:00) multi-repo grooming with
    # live auto-apply on LIVE repos (CAST_GROOM_AUTO_APPLY=1 set in the plist env).
    if [ -f "$SCRIPT_DIR/macos/cast-branch-groomer.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.branch-groomer.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-branch-groomer.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.branch-groomer"
    fi

    # Install cast-memory-consolidate.plist — weekly (Sun 05:30) memory lifecycle:
    # decay/dedup/archive/promote of agent_memories (B3 confidence-gated lifecycle).
    if [ -f "$SCRIPT_DIR/macos/cast-memory-consolidate.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.memory-consolidate.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-memory-consolidate.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.memory-consolidate"
    fi

    # Install cast-record-review.plist — weekly (Sun 07:00) record-review proposals report
    if [ -f "$SCRIPT_DIR/macos/cast-record-review.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.record-review.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-record-review.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.record-review"
    fi

    # Install cast-abandon-stale-runs.plist — stale agent_runs/sessions reaper.
    # StartInterval 7200 (every 2h) since v9.5.2; RunAtLoad=true since v10 I-2d
    # so a reinstall/boot fires one immediate catch-up sweep.
    if [ -f "$SCRIPT_DIR/macos/cast-abandon-stale-runs.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.abandon-stale-runs.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-abandon-stale-runs.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.abandon-stale-runs"
    fi

    # Install cast-maintenance.plist — daily maintenance sweep (03:47)
    if [ -f "$SCRIPT_DIR/macos/cast-maintenance.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.cast-maintenance.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-maintenance.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.cast-maintenance"
    fi

    # Install cast-db-backup.plist — daily cast.db backup to off-radius dir (02:00)
    if [ -f "$SCRIPT_DIR/macos/cast-db-backup.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.db-backup.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-db-backup.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.db-backup"
    fi

    # Install cast-db-prune.plist — daily cast.db retention prune (03:30)
    if [ -f "$SCRIPT_DIR/macos/cast-db-prune.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.db-prune.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-db-prune.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.db-prune"
    fi

    # Install cast-misfire-audit.plist — weekly (Sun 06:30) misfire rank report.
    # Fail-open OBSERVER only: misfire only reads/ranks ~/.claude, never mutates.
    if [ -f "$SCRIPT_DIR/macos/cast-misfire-audit.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.misfire-audit.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-misfire-audit.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.misfire-audit"
    fi

    # Install cast-looptrip-scan.plist — nightly (04:45) looptrip scan against cast.db.
    # Fail-open OBSERVER only: post-hoc scan for later FP-rate review, not a gate.
    if [ -f "$SCRIPT_DIR/macos/cast-looptrip-scan.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.looptrip-scan.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-looptrip-scan.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.looptrip-scan"
    fi

    # Install cast-tidy.plist — daily cast tidy housekeeping (03:00)
    if [ -f "$SCRIPT_DIR/macos/cast-tidy.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.tidy.plist"
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-tidy.plist" > "$PLIST_DEST"
        cast_launchctl_reload "$PLIST_DEST" "com.cast.tidy"
    fi

    # Retire com.cast.mlx-server (dead local-model-routing daemon, removed v9 A6).
    # Idempotently remove any stale plist left by the pre-retirement setup; ccr now
    # routes to Ollama directly (see config/cast-ccr-config.json).
    _mlx_plist_dest="$LAUNCH_AGENTS_DIR/com.cast.mlx-server.plist"
    if [ -f "$_mlx_plist_dest" ]; then
        cast_launchctl_unload "$_mlx_plist_dest"
        rm -f "$_mlx_plist_dest"
        info "  Removed retired daemon plist: $_mlx_plist_dest (com.cast.mlx-server)"
    fi

    # Install cast-litestream.plist — continuous DB replication daemon (opt-in).
    # Gated on litestream being installed; idempotently removes the plist when absent.
    PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.litestream.plist"
    if command -v litestream >/dev/null 2>&1 && [ -f "$SCRIPT_DIR/macos/cast-litestream.plist" ]; then
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-litestream.plist" > "$PLIST_DEST"

        cast_launchctl_reload "$PLIST_DEST" "com.cast.litestream"
    else
        info "  litestream not installed — replication daemon not registered (opt-in: brew install benbjohnson/litestream/litestream)"
        # Idempotent cleanup: remove any previously installed plist so the daemon
        # does not run on a machine that no longer has litestream.
        cast_launchctl_unload "$PLIST_DEST"
        rm -f "$PLIST_DEST"
    fi

    # Best-effort: run litestream setup (advisory — non-fatal if litestream not installed).
    if [ -f "$CLAUDE_DIR/scripts/cast-litestream-setup.sh" ]; then
        bash "$CLAUDE_DIR/scripts/cast-litestream-setup.sh" || true
    fi

    # Install cast-otel-collector.plist (dormant) — native OTLP→cast.db collector daemon.
    # Telemetry is OFF BY DEFAULT. The plist is written with RunAtLoad=false so it does
    # NOT auto-start at login. Activate explicitly with: bash scripts/cast-otel.sh enable
    # Maintainer: run install.sh --personal to deploy managed-settings-personal/12-otel.json
    # which sets the env keys; then run cast-otel.sh enable to start the daemon.
    if [ -f "$SCRIPT_DIR/macos/cast-otel-collector.plist" ]; then
        PLIST_DEST="$LAUNCH_AGENTS_DIR/com.cast.otel-collector.plist"
        # Preserve an already opt-in-enabled collector (§10.12): cast-otel.sh enable sets
        # RunAtLoad=true via PlistBuddy. A plain reinstall must NOT silently regress an enabled
        # collector back to dormant. Fresh / non-maintainer installs have no prior plist (or
        # RunAtLoad=false) so they stay dormant — telemetry is opt-in OFF by default (§4.1).
        _otel_was_enabled=false
        # Capture first, compare after: `PlistBuddy | grep -q` under pipefail can SIGPIPE PlistBuddy
        # when grep exits on the first match, flipping the condition false.
        _otel_ral=""
        if [ -f "$PLIST_DEST" ]; then
            _otel_ral="$(/usr/libexec/PlistBuddy -c "Print :RunAtLoad" "$PLIST_DEST" 2>/dev/null || true)"
        fi
        if [ "$_otel_ral" = "true" ]; then
            _otel_was_enabled=true
        fi
        unset _otel_ral
        sed "s|__HOME__|$HOME|g" "$SCRIPT_DIR/macos/cast-otel-collector.plist" > "$PLIST_DEST"
        if [ "$_otel_was_enabled" = "true" ]; then
            /usr/libexec/PlistBuddy -c "Set :RunAtLoad true" "$PLIST_DEST" 2>/dev/null || true
            info "  Reinstalled (enabled): $PLIST_DEST — RunAtLoad preserved (was opt-in enabled)"
        else
            info "  Installed (dormant): $PLIST_DEST — activate with: bash scripts/cast-otel.sh enable"
        fi
    fi
fi

# --- Install git hooks (pre-commit, post-commit, post-merge, pre-push) ---
# Git hooks run in the user's UNSANDBOXED terminal, so they must not live in an agent-writable
# repo dir: deploy byte-identical copies to $CLAUDE_DIR/githooks/ (denied to agent edits by
# managed-settings.d/11-deny.json) and point core.hooksPath at THAT absolute dir. The installed
# hooks call only installed ~/.claude/scripts/* (the repo is passed as data via CAST_REPO_ROOT).
# Refuses a symlinked destination dir/file or a non-regular source; each file is staged to a
# temp name and renamed over the target (rename replaces a dir entry, never writes through one).
GITHOOKS_DIR="$CLAUDE_DIR/githooks"
info "Installing git hooks..."
if [ -L "$GITHOOKS_DIR" ] || { [ -e "$GITHOOKS_DIR" ] && [ ! -d "$GITHOOKS_DIR" ]; }; then
    error "ERROR: install.sh aborted — $GITHOOKS_DIR is a symlink or not a directory; refusing to deploy git hooks through it."
    exit 1
fi
mkdir -p "$GITHOOKS_DIR"
for _gh_name in pre-commit post-commit post-merge pre-push cold-start-baseline.txt; do
    _gh_src="$SCRIPT_DIR/.githooks/$_gh_name"
    _gh_dest="$GITHOOKS_DIR/$_gh_name"
    _gh_mode=755
    [ "$_gh_name" = "cold-start-baseline.txt" ] && _gh_mode=644
    if [ -L "$_gh_src" ] || [ ! -f "$_gh_src" ]; then
        error "ERROR: install.sh aborted — .githooks/$_gh_name is missing or not a regular file."
        exit 1
    fi
    if [ -L "$_gh_dest" ] || { [ -e "$_gh_dest" ] && [ ! -f "$_gh_dest" ]; }; then
        error "ERROR: install.sh aborted — $_gh_dest is a symlink or not a regular file; refusing to overwrite it."
        exit 1
    fi
    _gh_tmp="$(mktemp "$GITHOOKS_DIR/.install-XXXXXX")" || { error "ERROR: install.sh aborted — could not stage $_gh_name."; exit 1; }
    if ! { cp "$_gh_src" "$_gh_tmp" && chmod "$_gh_mode" "$_gh_tmp" && mv -f "$_gh_tmp" "$_gh_dest"; }; then
        rm -f "$_gh_tmp"
        error "ERROR: install.sh aborted — could not install $_gh_name."
        exit 1
    fi
done
unset _gh_name _gh_src _gh_dest _gh_mode _gh_tmp
success "  Git hooks installed: $GITHOOKS_DIR"

# --- Wire git hooks: core.hooksPath = the ABSOLUTE installed dir ---
# Never write the repo's git config under a test/CI/temp HOME (same guard as launchctl above,
# minus CAST_INSTALL_NO_LAUNCHCTL, which is launchd-specific):
# a temp-HOME path must not land in a real repo's config, and CI checkouts are throwaway.
_cast_skip_hookspath() {
    [ -n "${CI:-}" ] && return 0
    [ -n "${CLAUDE_SUBPROCESS:-}" ] && return 0
    [ -f "$HOME/.cast-test-home" ] && return 0   # BATS temp-HOME sentinel
    case "$HOME" in
        /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) return 0 ;;
    esac
    return 1
}
if _cast_skip_hookspath; then
    warn "  core.hooksPath NOT written (test/CI/temp HOME) — repo git config untouched"
elif git -C "$SCRIPT_DIR" config core.hooksPath "$GITHOOKS_DIR" 2>/dev/null; then
    success "  core.hooksPath -> $GITHOOKS_DIR"
else
    warn "  Could not set core.hooksPath — run: git config core.hooksPath $GITHOOKS_DIR"
fi

# --- Prune old install-snapshot backups (keep last 5) ---
# Matches only timestamped dirs created by this script: YYYYMMDD-HHMMSS
# Never touches cast-db-*.db files, _*backup* ad-hoc snapshots, or any
# non-timestamp entry — safety guard validated before each rm -rf.
_prune_install_snapshots() {
  local backup_base="$CLAUDE_DIR/backups"
  [ -d "$backup_base" ] || return 0
  local keep_n=5
  # Collect only dirs matching the timestamp pattern (install.sh creates these)
  local snapshot_dirs=()
  while IFS= read -r -d '' d; do
    local dname
    dname="$(basename "$d")"
    if [[ "$dname" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then
      snapshot_dirs+=("$d")
    fi
  done < <(find "$backup_base" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null | sort -z)

  local total="${#snapshot_dirs[@]}"
  if [[ "$total" -le "$keep_n" ]]; then
    return 0
  fi

  # Delete oldest dirs beyond keep_n (array is sorted ascending by name = chronological)
  local delete_count=$(( total - keep_n ))
  local pruned=0
  for (( i=0; i<delete_count; i++ )); do
    local target="${snapshot_dirs[$i]}"
    local tname
    tname="$(basename "$target")"
    # Final safety: re-validate pattern + ensure strictly inside backup_base
    if [[ ! "$tname" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then
      warn "  Skipping prune — unexpected dir name: $tname"
      continue
    fi
    local real_target real_base
    real_target="$(cd "$target" && pwd)"
    real_base="$(cd "$backup_base" && pwd)"
    if [[ "$real_target" != "$real_base"/* ]]; then
      warn "  Skipping prune — $tname is not inside backup base"
      continue
    fi
    rm -rf "$target"
    pruned=$(( pruned + 1 ))
  done
  if [[ "$pruned" -gt 0 ]]; then
    info "  Pruned $pruned old install snapshot(s) (keeping $keep_n most recent)"
  fi
}
_prune_install_snapshots

# --- Write the install integrity manifest (DETECTION of post-install tampering) ---
# $CLAUDE_DIR/install-manifest.sha256: "<sha256>  <path relative to ~/.claude>" for every file this
# install deployed under scripts/ and githooks/ plus config/policies.json, preceded by the repo that
# ran the install and the expected core.hooksPath ("-" when wiring was skipped under a test/CI/temp
# HOME). The SessionStart health hook and `cast doctor` (scripts/cast-install-integrity.py) verify it:
# git hooks run unsandboxed, and a deleted ~/.claude/githooks means git runs NO hooks, silently.
# Hashes the files as they sit on disk NOW (the deployed bytes), written via temp + rename. Nothing is
# skipped silently: any hashing/writing failure aborts the install.
info "Writing install integrity manifest..."
_mf_dest="$CLAUDE_DIR/install-manifest.sha256"
if [ -L "$_mf_dest" ] || { [ -e "$_mf_dest" ] && [ ! -f "$_mf_dest" ]; }; then
    error "ERROR: install.sh aborted — $_mf_dest is a symlink or not a regular file; refusing to overwrite it."
    exit 1
fi
case "$SCRIPT_DIR$GITHOOKS_DIR" in
    *$'\n'*|*\\*) error "ERROR: install.sh aborted — repo/githooks path contains a newline or backslash; cannot record it in the manifest."; exit 1 ;;
esac
if command -v shasum >/dev/null 2>&1; then _mf_sha=(shasum -a 256)
elif command -v sha256sum >/dev/null 2>&1; then _mf_sha=(sha256sum)
else error "ERROR: install.sh aborted — neither shasum nor sha256sum found; cannot write the integrity manifest."; exit 1
fi
_mf_files=()
for _mf_src in "$SCRIPT_DIR"/scripts/*; do
    [ -e "$_mf_src" ] || [ -L "$_mf_src" ] || continue   # unmatched glob (literal scripts/*)
    [ -d "$_mf_src" ] && continue                        # subdirectories (migrations/ handled below)
    if [ ! -f "$_mf_src" ]; then   # dangling symlink / FIFO / socket: fail closed, never skip silently
        error "ERROR: install.sh aborted — scripts/ entry is not a regular file: $_mf_src"; exit 1
    fi
    _mf_base="$(basename "$_mf_src")"
    _mf_files+=("scripts/${_mf_base%.template}")
done
if [ -d "$SCRIPT_DIR/scripts/migrations" ]; then
    for _mf_src in "$SCRIPT_DIR"/scripts/migrations/*.sql; do
        [ -f "$_mf_src" ] || continue
        _mf_files+=("scripts/migrations/$(basename "$_mf_src")")
    done
fi
_mf_files+=(githooks/pre-commit githooks/post-commit githooks/post-merge githooks/pre-push githooks/cold-start-baseline.txt config/policies.json)
for _mf_rel in "${_mf_files[@]}"; do
    case "$_mf_rel" in
        *$'\n'*|*\\*|*$'\t'*) error "ERROR: install.sh aborted — deployed file name has a newline, tab or backslash: scripts/…; cannot record it in the manifest."; exit 1 ;;
    esac
    if [ -L "$CLAUDE_DIR/$_mf_rel" ] || [ ! -f "$CLAUDE_DIR/$_mf_rel" ]; then
        error "ERROR: install.sh aborted — deployed file $_mf_rel is missing, a symlink, or not a regular file; cannot hash it."
        exit 1
    fi
done
_mf_sorted_arr=()
while IFS= read -r _mf_line; do _mf_sorted_arr+=("$_mf_line"); done < <(printf '%s\n' "${_mf_files[@]}" | LC_ALL=C sort)
if [ "${#_mf_sorted_arr[@]}" -ne "${#_mf_files[@]}" ]; then
    error "ERROR: install.sh aborted — could not sort the manifest file list."
    exit 1
fi
if ! _mf_out="$(cd "$CLAUDE_DIR" && "${_mf_sha[@]}" "${_mf_sorted_arr[@]}")"; then
    error "ERROR: install.sh aborted — hashing the deployed files failed; refusing to write a partial integrity manifest."
    exit 1
fi
if [ "$(printf '%s\n' "$_mf_out" | wc -l | tr -d ' ')" != "${#_mf_files[@]}" ]; then
    error "ERROR: install.sh aborted — hash count does not match the deployed file count; refusing to write a partial integrity manifest."
    exit 1
fi
if stat -c '%a' / >/dev/null 2>&1; then _mf_stat=(stat -c '%a %n'); else _mf_stat=(stat -f '%Lp %N'); fi   # GNU first: BSD rejects -c
if ! _mf_modes="$(cd "$CLAUDE_DIR" && "${_mf_stat[@]}" "${_mf_sorted_arr[@]}")" \
        || [ "$(printf '%s\n' "$_mf_modes" | wc -l | tr -d ' ')" != "${#_mf_files[@]}" ]; then
    error "ERROR: install.sh aborted — could not read the deployed file modes; refusing to write a partial integrity manifest."
    exit 1
fi
if _cast_skip_hookspath; then _mf_hp="-"; else _mf_hp="$GITHOOKS_DIR"; fi
_mf_tmp="$(mktemp "$CLAUDE_DIR/.install-manifest-XXXXXX")" || { error "ERROR: install.sh aborted — could not stage the integrity manifest."; exit 1; }
if ! { printf '# cast-install-manifest v2\n# repo: %s\n# hooks-path: %s\n%s\n%s\n' "$SCRIPT_DIR" "$_mf_hp" \
        "$(printf '%s\n' "$_mf_modes" | sed 's/^/# mode: /')" "$_mf_out" > "$_mf_tmp" \
        && chmod 644 "$_mf_tmp" && mv -f "$_mf_tmp" "$_mf_dest"; }; then
    rm -f "$_mf_tmp"
    error "ERROR: install.sh aborted — could not write the integrity manifest."
    exit 1
fi
# Unmanaged files where code is loaded from (a planted scripts/json.py shadows the stdlib for the
# un-isolated dispatcher): the checker alarms on them; say so loudly NOW. They are never blessed into
# the manifest (leftovers of deleted scripts must be removed by hand: install never reconciles deletions).
# Membership is a pipe-free `case` over a newline-delimited list: `printf | grep -q` under
# `set -o pipefail` fails when grep exits on an early match and printf takes EPIPE (false UNMANAGED).
_mf_list=$'\n'"$(printf '%s\n' "${_mf_files[@]}")"$'\n'
for _mf_dir in scripts scripts/migrations; do
    # NUL-delimited so a filename containing a newline is one entry, not bogus split names.
    # find -H follows a symlinked scan root (as ls -A did) but not the entries inside it.
    # find on a missing dir errors to /dev/null; `|| true` keeps set -e/pipefail quiet inside <(...).
    while IFS= read -r -d '' _mf_p; do
        _mf_u="${_mf_p##*/}"
        case "$_mf_u" in .DS_Store|__pycache__) continue ;; esac
        [ "$_mf_dir/$_mf_u" = "scripts/migrations" ] && continue
        # A name containing a newline can never be a managed name (and would defeat the
        # newline-delimited membership match below), so it always warns.
        case "$_mf_u" in
            *$'\n'*)
                warn "  UNMANAGED file in ~/.claude/$_mf_dir: $(_cast_clean "$_mf_u") — not deployed by this install; remove it (the health hook and cast doctor will alarm on it)"
                continue
                ;;
        esac
        case "$_mf_list" in
            *$'\n'"$_mf_dir/$_mf_u"$'\n'*) ;;
            *)
                warn "  UNMANAGED file in ~/.claude/$_mf_dir: $(_cast_clean "$_mf_u") — not deployed by this install; remove it (the health hook and cast doctor will alarm on it)"
                ;;
        esac
    done < <(find -H "$CLAUDE_DIR/$_mf_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null || true)
done
success "  Integrity manifest: $_mf_dest (${#_mf_files[@]} files)"
unset _mf_stat _mf_modes _mf_dir _mf_u _mf_p _mf_dest _mf_sha _mf_files _mf_src _mf_base _mf_rel _mf_tmp _mf_hp _mf_sorted_arr _mf_line _mf_out _mf_list

# --- Update README stats ---
bash "$SCRIPT_DIR/scripts/gen-stats.sh" 2>/dev/null || true

# --- Summary ---
printf "\n${GREEN}${BOLD}Installation complete! (CAST v${CAST_VERSION})${NC}\n\n"
printf "  Installed: $AGENT_COUNT agents, $CMD_COUNT commands, $SKILL_COUNT skills\n\n"
printf "Next steps:\n"
printf "  1. Run ${BOLD}cast status${NC} to verify\n"
printf "  2. Run ${BOLD}cast doctor${NC} for health check\n"
printf "  3. Run ${BOLD}cast agents${NC} to see installed agents\n\n"
if [ "$INSTALL_PERSONAL" = false ]; then
    printf "  Tip: Run ${BOLD}bash install.sh --personal${NC} to also install personal-overlay files from agents/personal/, rules-personal/, skills-personal/, and managed-settings-personal/ (for clones that populate them).\n\n"
fi
