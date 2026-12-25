#!/usr/bin/env bats

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'helpers/setup'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

setup() {
  setup_temp_home
}

teardown() {
  teardown_temp_home
}

# Helper: run install.sh non-interactively (v3 has no menu).
# CAST_INSTALL_FORCE=1 bypasses the dirty-tree guard so tests can run in any working-tree state.
run_install() {
  CAST_INSTALL_FORCE=1 bash "$REPO_DIR/install.sh" 2>&1
  return $?
}

run_install_personal() {
  CAST_INSTALL_FORCE=1 bash "$REPO_DIR/install.sh" --personal 2>&1
  return $?
}

# =============================================================================
# Install (v3 — flat, non-interactive)
# =============================================================================

@test "Install: creates ~/.claude directory structure" {
  run_install

  [ -d "$HOME/.claude/agents" ]
  [ -d "$HOME/.claude/commands" ]
  [ -d "$HOME/.claude/skills" ]
  [ -d "$HOME/.claude/rules" ]
  [ -d "$HOME/.claude/plans" ]
  [ -d "$HOME/.claude/briefings" ]
  [ -d "$HOME/.claude/agent-memory-local" ]
}

@test "Install: installs all core agents (no personal overlay)" {
  run_install

  local count
  count=$(ls -1 "$HOME/.claude/agents/"*.md 2>/dev/null | wc -l | tr -d ' ')
  # merge converted to skill + 7 agents retired + email-drafter merged into docs in v7 Phase 4.5;
  # +2 agents added Phase 4.5.4 (eval-writer, pr-reviewer); portfolio-sync was personal/ (archived);
  # merge.md moved from archive back to core (v7.3 PR lifecycle chain); code-writer split into
  # frontend-writer/backend-writer + db-reader/infra-writer/report-writer/email-drafter added
  # (agent-roster-split 2026-07-11); core install has 27 agents
  [ "$count" -eq 27 ]
}

@test "Install: installs core skills (spot-check)" {
  run_install

  [ -d "$HOME/.claude/skills/briefing-writer" ]
  [ -d "$HOME/.claude/skills/git-activity" ]
  [ -d "$HOME/.claude/skills/merge" ]
  [ -d "$HOME/.claude/skills/orchestrate" ]
}

@test "Install: retired commands/skills are absent and /cast-doctor replaces /doctor" {
  local c s
  mkdir -p "$HOME/.claude/commands"
  for c in doctor feature secure test laconic merge orchestrate plan; do
    echo stale > "$HOME/.claude/commands/$c.md"
  done
  for s in careful-mode freeze-mode wizard ship plan; do
    mkdir -p "$HOME/.claude/skills/$s"
    echo stale > "$HOME/.claude/skills/$s/SKILL.md"
  done
  run_install

  for c in doctor feature secure test laconic merge orchestrate plan; do
    [ ! -e "$HOME/.claude/commands/$c.md" ]
  done
  for s in careful-mode freeze-mode wizard ship plan; do
    [ ! -e "$HOME/.claude/skills/$s" ]
  done
  [ -f "$HOME/.claude/commands/cast-doctor.md" ]
  for s in laconic merge orchestrate; do
    [ -f "$HOME/.claude/skills/$s/SKILL.md" ]
  done
}

@test "Install: default install (no --personal) does NOT install project-catalog" {
  # project-catalog is now personal-gated; core install must not write it
  run_install
  [ ! -e "$HOME/.claude/skills/project-catalog/SKILL.md" ]
}

@test "Install: --personal install writes project-catalog stub on fresh HOME" {
  # No pre-existing skill; --personal install must copy the stub
  run_install_personal
  [ -f "$HOME/.claude/skills/project-catalog/SKILL.md" ]
  # The installed file must not be empty
  [ -s "$HOME/.claude/skills/project-catalog/SKILL.md" ]
}

@test "Install: --personal install preserves user-populated project-catalog on reinstall" {
  # First personal install — stub is written
  run_install_personal
  [ -f "$HOME/.claude/skills/project-catalog/SKILL.md" ]

  # Simulate user populating the catalog with real project data
  echo "MY_REAL_PROJECT_CATALOG_SENTINEL" > "$HOME/.claude/skills/project-catalog/SKILL.md"

  # Second personal install — user content must NOT be overwritten (skip-if-exists)
  run_install_personal
  grep -q "MY_REAL_PROJECT_CATALOG_SENTINEL" "$HOME/.claude/skills/project-catalog/SKILL.md"
}

@test "Install: dead skills (compact-discipline, thinking-budget) are absent after install" {
  # Pre-create them in the temp HOME to verify the rm cleanup removes them
  mkdir -p "$HOME/.claude/skills/compact-discipline"
  echo "stale" > "$HOME/.claude/skills/compact-discipline/SKILL.md"
  mkdir -p "$HOME/.claude/skills/thinking-budget"
  echo "stale" > "$HOME/.claude/skills/thinking-budget/SKILL.md"

  run_install

  [ ! -e "$HOME/.claude/skills/compact-discipline" ]
  [ ! -e "$HOME/.claude/skills/thinking-budget" ]
}

@test "Install: .template extension stripped from rules" {
  run_install

  [ -f "$HOME/.claude/rules/stack-context.md" ]
  [ ! -f "$HOME/.claude/rules/stack-context.md.template" ]
}

@test "Install: scripts are executable" {
  run_install

  [ -x "$HOME/.claude/scripts/tidy.sh" ]
}

@test "Backup: existing agents dir is backed up before overwrite" {
  # First install
  run_install

  # Second install — should trigger backup
  run_install

  # A backup directory should exist containing an agents/ subdirectory
  local backup_base="$HOME/.claude/backups"
  [ -d "$backup_base" ]

  # Find the backup dir (there may be two if both runs created one, we need at least one with agents/)
  local found=false
  for dir in "$backup_base"/*/; do
    if [ -d "${dir}agents" ]; then
      found=true
      break
    fi
  done
  [ "$found" = true ]
}

@test "Install: migrations/ directory and SQL files are copied to ~/.claude/scripts/migrations/" {
  run_install

  [ -d "$HOME/.claude/scripts/migrations" ]
  # At least one .sql file must exist after install
  local sql_count
  sql_count=$(ls -1 "$HOME/.claude/scripts/migrations/"*.sql 2>/dev/null | wc -l | tr -d ' ')
  [ "$sql_count" -gt 0 ]
  # Verify the known migration file is present
  [ -f "$HOME/.claude/scripts/migrations/009_cast_framework_fixes.sql" ]
}

@test "Rules: existing rule file is not overwritten" {
  # First install
  run_install

  # Modify a rule file
  echo "CUSTOM_MARKER" >> "$HOME/.claude/rules/working-conventions.md"

  # Second install
  run_install

  # The custom marker should still be there (file was not overwritten)
  grep -q "CUSTOM_MARKER" "$HOME/.claude/rules/working-conventions.md"
}

@test "Dirty-tree guard: exits 1 with dirty scripts/ directory" {
  # Use a temp git repo so the guard fires based on a controlled dirty state,
  # without polluting the real working tree.
  # core.hooksPath=/dev/null prevents CAST pre-commit hooks from firing in the fixture.
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"

  # Now dirty the tree by modifying a tracked file
  echo "# test change" >> "$tmp_repo/scripts/gen-stats.sh"
  git -C "$tmp_repo" add scripts/gen-stats.sh

  # Run install.sh from the temp repo — should exit 1 due to dirty tree
  run bash "$tmp_repo/install.sh"
  [ "$status" -eq 1 ]

  # Verify error message mentions "uncommitted changes"
  [[ "$output" =~ "uncommitted changes" ]]
}

@test "Dirty-tree guard: allows install.sh to proceed with clean tree" {
  # Use a temp git repo with a clean tree — guard should not fire.
  # core.hooksPath=/dev/null prevents CAST pre-commit hooks from firing in the fixture.
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"

  # Tree is clean — install.sh should exit 0 (guard passes through)
  run bash "$tmp_repo/install.sh"
  [ "$status" -eq 0 ]
}

@test "Dirty-tree guard: CAST_INSTALL_FORCE=1 bypasses guard with dirty tree" {
  # Use a temp git repo and make it dirty.
  # core.hooksPath=/dev/null prevents CAST pre-commit hooks from firing in the fixture.
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  echo "# force test" >> "$tmp_repo/scripts/gen-stats.sh"
  git -C "$tmp_repo" add scripts/gen-stats.sh

  # With CAST_INSTALL_FORCE=1, install.sh should succeed despite dirty tree
  run env CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -eq 0 ]
}

# Helper: build a clean throwaway git repo copy of the source tree; echoes its path.
# core.hooksPath=/dev/null prevents CAST pre-commit hooks from firing in the fixture.
make_clean_tmp_repo() {
  local tmp_repo
  # Under bats' per-test dir (bats owns cleanup). Detached git auto-maintenance after the big
  # commit can write into .git during teardown ("rm: .git: Directory not empty", main 2026-10-05).
  tmp_repo="$(mktemp -d "$BATS_TEST_TMPDIR/repo.XXXXXX")"
  cp -R "$REPO_DIR/." "$tmp_repo/"
  # Discard any inherited .git (CI's detached pull/N/merge state).
  rm -rf "$tmp_repo/.git"
  git -C "$tmp_repo" -c core.hooksPath=/dev/null init -q
  git -C "$tmp_repo" config gc.auto 0
  git -C "$tmp_repo" config maintenance.auto false
  git -C "$tmp_repo" config maintenance.autoDetach false
  git -C "$tmp_repo" add -A
  git -C "$tmp_repo" -c user.email="test@example.com" -c user.name="Test" \
    -c core.hooksPath=/dev/null commit -q -m "init"
  echo "$tmp_repo"
}

@test "Dirty-tree guard: aborts on an uncommitted tracked change in managed-settings.d/" {
  # An unstaged edit to an owned enforcement fragment must not deploy on reinstall.
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  echo "# loosened" >> "$tmp_repo/managed-settings.d/12-ask.json"

  run bash "$tmp_repo/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "uncommitted changes" ]]
  # Guard runs before any deploy step: nothing may have been written to the temp HOME.
  [ ! -e "$HOME/.claude/managed-settings.d" ]
  [ ! -e "$HOME/.claude/agents" ]
}

@test "Dirty-tree guard: aborts on an untracked new file in managed-settings.d/ (guard covers untracked)" {
  # Guard semantics: the untracked branch (`status --porcelain | grep '^??'`) applies to every
  # guarded pathspec, so a brand-new fragment is refused just like a modified tracked one.
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  echo '{}' > "$tmp_repo/managed-settings.d/99-untracked.json"

  run bash "$tmp_repo/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "uncommitted changes" ]]
  [ ! -e "$HOME/.claude/managed-settings.d" ]
}

@test "Dirty-tree guard: CAST_INSTALL_FORCE=1 bypasses guard with dirty managed-settings.d/" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  echo '{}' > "$tmp_repo/managed-settings.d/99-untracked.json"

  # Without the bypass this state aborts (previous test); with it, install proceeds and deploys.
  run env CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -eq 0 ]
  [ -f "$HOME/.claude/managed-settings.d/99-untracked.json" ]
}

@test "Dirty-tree guard: every deploy-source path is guarded (untracked file and tracked edit, listing names the file)" {
  # Independent oracle (deliberately NOT read from install.sh): the repo paths install.sh deploys
  # from, per its deploy map. Dropping any entry from install.sh's GUARD_PATHS fails that row.
  # The guard exits before any deploy step, so each probe is fast.
  local -a guarded
  guarded=(agents/ commands/ skills/ rules-core/ scripts/ bin/ config/ managed-settings.d/
    macos/ tools/justfile cast/ VERSION skills-personal/ managed-settings-personal/ rules-personal/)
  local tmp_repo failures="" entry probe tracked
  tmp_repo="$(make_clean_tmp_repo)"

  for entry in "${guarded[@]}"; do
    # Each row must start from a clean guarded tree (else a prior row's leftover could pass it).
    [ -z "$(git -C "$tmp_repo" status --porcelain --untracked-files=all)" ] \
      || failures="$failures [dirty-before:$entry]"

    # (1) untracked file under a directory entry
    if [[ "$entry" == */ ]]; then
      probe="${entry}zz-guard-probe.txt"
      mkdir -p "$tmp_repo/$entry" # a guarded dir may be absent from the repo (rules-personal/)
      echo probe > "$tmp_repo/$probe"
      run bash "$tmp_repo/install.sh"
      { [ "$status" -eq 1 ] && [[ "$output" == *"$probe"* ]]; } || failures="$failures [untracked:$entry]"
      rm -f "$tmp_repo/$probe"
    fi

    # (2) edit to a tracked file under (or equal to) the entry
    tracked="$entry"
    if [[ "$entry" == */ ]]; then
      tracked="$(git -C "$tmp_repo" ls-files -- "$entry" | head -1)"
    fi
    if [ -n "$tracked" ]; then
      cp -p "$tmp_repo/$tracked" "$HOME/.probe-saved"
      echo "# guard probe" >> "$tmp_repo/$tracked"
      run bash "$tmp_repo/install.sh"
      { [ "$status" -eq 1 ] && [[ "$output" == *"$tracked"* ]]; } || failures="$failures [tracked:$entry]"
      cp -p "$HOME/.probe-saved" "$tmp_repo/$tracked"
    fi
  done

  [ -z "$failures" ] || { echo "unguarded rows:$failures" >&2; return 1; }
}

@test "Dirty-tree guard: untracked-only dirt is listed by file (even with showUntrackedFiles=no) and says commit or remove" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # An untracked file inside a NEW subdirectory: default porcelain would collapse it to the dir.
  mkdir -p "$tmp_repo/config/zz-newdir"
  echo '{}' > "$tmp_repo/config/zz-newdir/untracked-only.json"
  # A user/repo setting that hides untracked files must not defeat the guard.
  git -C "$tmp_repo" config status.showUntrackedFiles no

  run bash "$tmp_repo/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"config/zz-newdir/untracked-only.json"* ]]
  [[ "$output" == *"Commit or remove"* ]]
  # CAST forbids stash: the footer must not recommend it.
  [[ "$output" != *"stash"* ]]
}

@test "Dirty-tree guard: outside a git work tree fails closed with a message (not silently)" {
  local not_git
  not_git="$(mktemp -d)"
  cp "$REPO_DIR/install.sh" "$not_git/install.sh"

  # Ceiling keeps git from discovering an enclosing repo above the temp dir.
  run env GIT_CEILING_DIRECTORIES="$(dirname "$not_git")" bash "$not_git/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a usable git work tree"* ]]
  [ ! -e "$HOME/.claude" ]

  rm -rf "$not_git"
}

@test "Dirty-tree guard: an uncommitted file under rules-personal/ aborts install (--personal deploy source is guarded)" {
  # install.sh --personal deploys rules-personal/* into ~/.claude/rules; an uncommitted edit there
  # must not ship on the next reinstall. Fixture dir is created fresh (it is absent from the repo).
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  mkdir -p "$tmp_repo/rules-personal"
  echo "# guard probe" > "$tmp_repo/rules-personal/zz-guard-probe.md"

  run bash "$tmp_repo/install.sh" --personal
  [ "$status" -eq 1 ]
  [[ "$output" == *"uncommitted changes"* ]]
  [[ "$output" == *"rules-personal/zz-guard-probe.md"* ]]
  # Guard runs before any deploy step: nothing may have been written to the temp HOME.
  [ ! -e "$HOME/.claude" ]
}

# Helper: add + commit a broken-python fixture so the clean-tree guard passes and ONLY the
# compile gate can reject the install. $1 = tmp repo, $2 = file name under scripts/, $3 = source.
commit_py_fixture() {
  printf '%s\n' "$3" > "$1/scripts/$2"
  git -C "$1" add "scripts/$2"
  git -C "$1" -c user.email="test@example.com" -c user.name="Test" \
    -c core.hooksPath=/dev/null commit -q -m "fixture $2"
}

@test "Compile gate: a script that does not compile aborts install and writes nothing to ~/.claude" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-broken.py 'def x(:'

  # No CAST_INSTALL_FORCE: tree is clean (fixture committed), so the dirty-tree guard passes and
  # the abort below can only come from the compile gate.
  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"zz-broken.py"* ]]
  [[ "$output" == *"does not compile"* ]]
  [[ "$output" == *"SyntaxError"* ]]
  [[ "$output" != *"uncommitted changes"* ]]
  # Gate runs before the first write (backups/mkdirs/copies): ~/.claude must not even exist.
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: CAST_INSTALL_FORCE=1 does NOT bypass the compile gate" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # Untracked + FORCE: the dirty-tree guard is bypassed, so only the compile gate can stop this.
  printf '%s\n' 'def x(:' > "$tmp_repo/scripts/zz-broken.py"

  run env CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"zz-broken.py"* ]]
  [[ "$output" == *"does not compile"* ]]
  [ ! -e "$HOME/.claude/scripts" ]
  [ ! -e "$HOME/.claude/agents" ]
}

@test "Compile gate: a successful install leaves no __pycache__ or .pyc under the repo's scripts/" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # make_clean_tmp_repo cp -R's the live checkout, whose scripts/ may already hold gitignored
  # __pycache__ from earlier runs. Clear them from the COPY (bound to the bats tmpdir) so a
  # passing assertion proves this run wrote none.
  [[ "$tmp_repo" == "$BATS_TEST_TMPDIR"/* ]] || { echo "refusing to rm outside tmpdir: $tmp_repo" >&2; return 1; }
  find "$tmp_repo/scripts" -name '__pycache__' -type d -prune -exec rm -rf {} +
  find "$tmp_repo/scripts" -name '*.pyc' -type f -delete
  [ -z "$(find "$tmp_repo/scripts" \( -name '__pycache__' -o -name '*.pyc' \) | head -1)" ]

  run bash "$tmp_repo/install.sh"
  [ "$status" -eq 0 ]
  # The compile gate compiles in memory; a pyc written into the repo would be stray state.
  local stray
  stray="$(find "$tmp_repo/scripts" \( -name '__pycache__' -o -name '*.pyc' \) | head -3)"
  [ -z "$stray" ] || { echo "stray bytecode in repo: $stray" >&2; return 1; }
}

@test "Compile gate: syntax newer than the macOS system python3 is rejected via /usr/bin/python3" {
  # Hooks run bare `python3`, which can resolve to the system 3.9; a module using 3.10+ syntax
  # would fail to load there and silently disable its guard. Only meaningful when /usr/bin/python3
  # is a DIFFERENT, older interpreter than PATH's (macOS); skip elsewhere.
  # Mirrors install.sh: on Darwin without the Command Line Tools /usr/bin/python3 is a failing
  # shim that can pop a GUI installer dialog, so it is neither probed here nor used by the gate.
  { [ -x /usr/bin/python3 ] && { [ "$(uname -s)" != "Darwin" ] || xcode-select -p >/dev/null 2>&1; }; } \
    || skip "no usable /usr/bin/python3 (absent, or Darwin without Command Line Tools)"
  [ "$(realpath /usr/bin/python3)" != "$(realpath "$(command -v python3)")" ] \
    || skip "PATH python3 is /usr/bin/python3"
  /usr/bin/python3 -I -c 'import sys; sys.exit(0 if sys.version_info < (3, 10) else 1)' \
    || skip "/usr/bin/python3 is 3.10+"
  command -v python3 >/dev/null
  python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' \
    || skip "PATH python3 is older than 3.10"

  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-py310.py $'match 1:\n    case 1:\n        pass'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"zz-py310.py"* ]]
  [[ "$output" == *"/usr/bin/python3"* ]]
  [ ! -e "$HOME/.claude" ]
}

# Helper: commit everything in the tmp repo so the clean-tree guard passes and only the compile
# gate can reject the install.
commit_all_fixture() {
  git -C "$1" add -A
  git -C "$1" -c user.email="test@example.com" -c user.name="Test" \
    -c core.hooksPath=/dev/null commit -q -m "fixture"
}

@test "Compile gate: a symlinked .py under scripts/ is refused (deploy cp would follow it past the gate)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # Broken target lives OUTSIDE scripts/, so find -type f never sees it: only the symlink check can stop this.
  mkdir -p "$tmp_repo/zz-fixture"
  printf '%s\n' 'def x(:' > "$tmp_repo/zz-fixture/broken-target.txt"
  ln -s ../zz-fixture/broken-target.txt "$tmp_repo/scripts/zz-link.py"
  commit_all_fixture "$tmp_repo"

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"non-regular entry"* ]]
  [[ "$output" == *"scripts/zz-link.py"* ]]
  [[ "$output" != *"uncommitted changes"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: a FIFO named zz.py under scripts/ is refused without hanging" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  mkfifo "$tmp_repo/scripts/zz.py"

  # Without the gate the deploy `cp` blocks forever on the FIFO, so bound the run by hand
  # (no GNU `timeout` on stock macOS). fd 3/4 are closed so a leaked child can't hold bats' pipes.
  local out="$BATS_TEST_TMPDIR/fifo-install.out" pid i=0 rc=0
  CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh" >"$out" 2>&1 </dev/null 3>&- 4>&- &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    # Release a `cp` blocked opening the FIFO (open O_RDWR never blocks) so nothing leaks.
    { exec 7<>"$tmp_repo/scripts/zz.py"; } 2>/dev/null && exec 7>&-
    echo "install.sh HUNG on the FIFO (gate did not refuse it)" >&2
    return 1
  fi
  wait "$pid" || rc=$?
  [ "$rc" -ne 0 ]
  grep -q "non-regular entry" "$out"
  grep -q "scripts/zz.py" "$out"
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: scripts/ replaced by a symlink is refused (find would not descend, gate would fail open)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  mv "$tmp_repo/scripts" "$tmp_repo/zz-scripts-real"
  ln -s zz-scripts-real "$tmp_repo/scripts"

  # FORCE: with a symlinked scripts/ git's own pathspec check fails first (a different abort).
  # The compile gate has no FORCE bypass, so it must still stop this.
  run env CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/ is missing or is a symlink"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: a missing scripts/ is refused (empty file list must not skip the gate)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  [[ "$tmp_repo" == "$BATS_TEST_TMPDIR"/* ]] || { echo "refusing to rm outside tmpdir: $tmp_repo" >&2; return 1; }
  rm -rf "$tmp_repo/scripts"

  run env CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/ is missing or is a symlink"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: a scripts/ tree with zero .py files is refused (count 0 must not skip the gate)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  [[ "$tmp_repo" == "$BATS_TEST_TMPDIR"/* ]] || { echo "refusing to rm outside tmpdir: $tmp_repo" >&2; return 1; }
  find "$tmp_repo/scripts" -type f \( -name '*.py' -o -name '*.py.template' \) -delete

  run env CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"found no .py files"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: a failing find while listing scripts is refused (find status must not be hidden)" {
  local tmp_repo shim="$BATS_TEST_TMPDIR/shim"
  tmp_repo="$(make_clean_tmp_repo)"
  mkdir -p "$shim"
  # Pass the non-regular scan (-print) through; fail only the .py compile-gate listing
  # (-type f ... -print0). The case-collision -print0 scan (no -type f) passes through too.
  cat > "$shim/find" <<'SHIM'
#!/bin/bash
case "$*" in *"-type f"*-print0*) exit 3 ;; esac
exec /usr/bin/find "$@"
SHIM
  chmod +x "$shim/find"

  run env PATH="$shim:$PATH" CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not list scripts/*.py"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: a broken scripts/*.py.template is refused (deploy strips .template, so it ships as .py)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-tmpl.py.template 'def x(:'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"zz-tmpl.py.template"* ]]
  [[ "$output" == *"does not compile"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: control characters in a failing file name are stripped from the terminal output" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" $'zz-ctl\001x.py' 'def x(:'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"zz-ctl?x.py"* ]]
  [[ "$output" != *$'\001'* ]]
}

@test "Compile gate: UTF-8 C1 and bidi-override bytes in a failing file name never reach the terminal" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # U+0085 (C1 NEL: c2 85) and U+202E (RIGHT-TO-LEFT OVERRIDE: e2 80 ae) are valid UTF-8 that a
  # control-char strip leaves intact; every non-printable-ASCII byte must become '?'.
  commit_py_fixture "$tmp_repo" $'zz-u\xc2\x85\xe2\x80\xaex.py' 'def x(:'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not compile"* ]]
  [[ "$output" == *"zz-u?????x.py"* ]]
  local c1 bidi
  c1="$(printf '%s' "$output" | LC_ALL=C grep -c $'\xc2\x85' || true)"
  bidi="$(printf '%s' "$output" | LC_ALL=C grep -c $'\xe2\x80\xae' || true)"
  [ "$c1" = "0" ] || { echo "C1 bytes leaked to output" >&2; return 1; }
  [ "$bidi" = "0" ] || { echo "bidi-override bytes leaked to output" >&2; return 1; }
}

@test "Compile gate: an upper-case .PY under scripts/ is refused (case-insensitive FS would overwrite a deployed script ungated)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-case.PY 'def x(:'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"non-canonical Python file name"* ]]
  [[ "$output" == *"scripts/zz-case.PY"* ]]
  [[ "$output" != *"uncommitted changes"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: an upper-case .PY.template under scripts/ is refused" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-up.PY.template 'def x(:'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"non-canonical Python file name"* ]]
  [[ "$output" == *"scripts/zz-up.PY.template"* ]]
  [ ! -e "$HOME/.claude" ]
}

# Helper: succeed (rc 0) when $1 is on a case-insensitive filesystem (APFS default).
fs_is_case_insensitive() {
  local d="$1"
  : > "$d/cci-probe-a"
  : > "$d/CCI-PROBE-A"
  [ "$(find "$d" -maxdepth 1 -iname 'cci-probe-a' | wc -l | tr -d ' ')" = "1" ]
}

# Helper: install a `find` shim in $1 that, for the case-collision gate's own listing ONLY
# (first arg ends in /scripts AND -mindepth is present), runs the real find and then appends the
# NUL-separated names read from file $2. Every other find call passes through untouched.
make_collision_find_shim() {
  local shim="$1" fake="$2" real_find
  real_find="$(command -v find)"
  mkdir -p "$shim"
  cat > "$shim/find" <<SHIM
#!/bin/bash
"$real_find" "\$@" || exit \$?
case "\$1:\$*" in
  */scripts:*" -mindepth "*) cat "$fake" ;;
esac
SHIM
  chmod +x "$shim/find"
}

# Helper: run install.sh against $1 with the collision shim listing the NUL-separated names in
# $3 (a printf format + args are passed through printf '%s\0').
run_collision_shim() {
  local tmp_repo="$1" fake="$BATS_TEST_TMPDIR/fake-names" shim="$BATS_TEST_TMPDIR/shim"
  shift
  printf '%s\0' "$@" > "$fake"
  make_collision_find_shim "$shim" "$fake"
  run env PATH="$shim:$PATH" bash "$tmp_repo/install.sh"
}

@test "Case-collision gate: zz-dup.sh + ZZ-DUP.sh under scripts/ aborts install and writes nothing" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  if fs_is_case_insensitive "$BATS_TEST_TMPDIR"; then
    skip "case-insensitive filesystem cannot hold two case-variant names; see the find-shim tests"
  fi
  commit_py_fixture "$tmp_repo" zz-dup.sh 'true'
  commit_py_fixture "$tmp_repo" ZZ-DUP.sh 'true'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"differing only in case"* ]]
  [[ "$output" == *"zz-dup.sh"* ]]
  [[ "$output" == *"ZZ-DUP.sh"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Case-collision gate: ASCII pair via the listing shim names BOTH original spellings" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  run_collision_shim "$tmp_repo" "$tmp_repo/scripts/Zz-Fake.sh" "$tmp_repo/scripts/zz-fake.SH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"differing only in case"* ]]
  [[ "$output" == *"scripts/Zz-Fake.sh and scripts/zz-fake.SH"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Case-collision gate: non-ASCII pair (cafe-acute.sh vs upper-case) is a collision" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  run_collision_shim "$tmp_repo" "$tmp_repo/scripts/café.sh" "$tmp_repo/scripts/CAFÉ.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"differing only in case"* ]]
  # _cast_clean turns each non-ASCII byte into '?', so assert on the cleaned originals.
  [[ "$output" == *"scripts/caf??.sh and scripts/CAF??.sh"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Case-collision gate: NFC vs NFD spelling of the same name is a collision" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # e-acute precomposed (U+00E9, c3 a9) vs e + combining acute (U+0065 U+0301, 65 cc 81).
  run_collision_shim "$tmp_repo" "$tmp_repo/scripts/zz-nf"$'\xc3\xa9'".sh" "$tmp_repo/scripts/zz-nf"$'e\xcc\x81'".sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"differing only in case or Unicode normalization"* ]]
  [[ "$output" == *"scripts/zz-nf??.sh and scripts/zz-nfe??.sh"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Case-collision gate: fails closed when the scripts/ listing find fails" {
  local tmp_repo shim="$BATS_TEST_TMPDIR/shim" real_find
  tmp_repo="$(make_clean_tmp_repo)"
  real_find="$(command -v find)"
  mkdir -p "$shim"
  cat > "$shim/find" <<SHIM
#!/bin/bash
case "\$1:\$*" in
  */scripts:*" -mindepth "*) exit 3 ;;
esac
exec "$real_find" "\$@"
SHIM
  chmod +x "$shim/find"

  run env PATH="$shim:$PATH" bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"case-colliding file names (find failed)"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Case-collision gate: fails closed when python3 fails" {
  local tmp_repo shim="$BATS_TEST_TMPDIR/pyshim"
  tmp_repo="$(make_clean_tmp_repo)"
  mkdir -p "$shim"
  printf '#!/bin/bash\nexit 1\n' > "$shim/python3"
  chmod +x "$shim/python3"

  run env PATH="$shim:$PATH" bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"case-colliding file names (python3 failed)"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Shell syntax gate: an upper-case .SH with a syntax error is also checked (-iname)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-broken-up.SH 'if then fi'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/zz-broken-up.SH"* ]]
  [[ "$output" == *"shell syntax error"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Shell syntax gate: a scripts/*.sh with a syntax error aborts install, names it, writes nothing" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  commit_py_fixture "$tmp_repo" zz-broken.sh 'if then fi'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"scripts/zz-broken.sh"* ]]
  [[ "$output" == *"shell syntax error"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: a broken upper-case .PY in a scripts/ subdirectory is still compiled (-iname)" {
  local tmp_repo
  tmp_repo="$(make_clean_tmp_repo)"
  # Only top-level names are deployed (and canonical-name checked); a subdirectory case-variant
  # must still be compiled, so only the case-insensitive match can catch it.
  commit_py_fixture "$tmp_repo" eval-graders/zz-sub.PY 'def x(:'

  run bash "$tmp_repo/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"eval-graders/zz-sub.PY"* ]]
  [[ "$output" == *"does not compile"* ]]
  [ ! -e "$HOME/.claude" ]
}

@test "Compile gate: the temp file list is removed when install.sh is terminated mid-gate" {
  local tmp_repo shim="$BATS_TEST_TMPDIR/shim" tmpd="$BATS_TEST_TMPDIR/tmpd"
  local mark="$BATS_TEST_TMPDIR/shim.pid" out="$BATS_TEST_TMPDIR/term-install.out" pid i=0 rc=0
  tmp_repo="$(make_clean_tmp_repo)"
  mkdir -p "$shim" "$tmpd"
  # find shim: passes every scan through (including the case-collision -print0 listing) except the
  # .py compile-gate listing (-type f ... -print0), which records its pid and parks. The
  # compile-gate list file already exists (mktemp ran, trap armed) while find is parked, which is
  # the window in which a signal could leak it.
  cat > "$shim/find" <<SHIM
#!/bin/bash
case "\$*" in
  *"-type f"*-print0*) echo \$\$ > "$mark"; exec sleep 30 ;;
esac
exec /usr/bin/find "\$@"
SHIM
  chmod +x "$shim/find"

  TMPDIR="$tmpd" PATH="$shim:$PATH" CAST_INSTALL_FORCE=1 bash "$tmp_repo/install.sh" >"$out" 2>&1 </dev/null 3>&- 4>&- &
  pid=$!
  while [ ! -s "$mark" ] && kill -0 "$pid" 2>/dev/null && [ "$i" -lt 200 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -s "$mark" ] || { echo "install.sh never reached the listing step" >&2; kill "$pid" 2>/dev/null || true; return 1; }
  # The list file must exist now (otherwise this test would prove nothing about its removal).
  [ -n "$(ls "$tmpd"/cast-install-pylist.* 2>/dev/null)" ]

  kill -TERM "$pid"
  kill -TERM "$(cat "$mark")" 2>/dev/null || true
  i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null || true
    echo "install.sh did not exit on SIGTERM" >&2
    return 1
  fi
  wait "$pid" || rc=$?
  [ "$rc" -eq 143 ]
  [ -z "$(ls "$tmpd"/cast-install-pylist.* 2>/dev/null)" ] || { echo "leaked list file in $tmpd" >&2; return 1; }
  [ ! -e "$HOME/.claude" ]
}

@test "Owned fragment backup: prior copy is backed up with mode 600 even when the live file was 644" {
  mkdir -p "$HOME/.claude/managed-settings.d"
  # A differing live copy of a CAST-owned fragment, world-readable.
  echo '{"_planted":"differs-from-repo"}' > "$HOME/.claude/managed-settings.d/05-behavior.json"
  chmod 644 "$HOME/.claude/managed-settings.d/05-behavior.json"

  run_install

  local backup
  backup="$(ls -d "$HOME"/.claude/backups/*/managed-settings.d/05-behavior.json 2>/dev/null | head -1)"
  [ -n "$backup" ]
  grep -q "differs-from-repo" "$backup"
  # Portable mode check (no `stat -f`/`stat -c`): first 10 chars of `ls -l`.
  local mode
  mode="$(ls -l "$backup" | cut -c1-10)"
  [ "$mode" = "-rw-------" ]
}

@test "Backup retention: keeps only the 5 most recent install snapshots" {
  # Pre-populate 7 fake timestamp dirs in the isolated temp HOME backups dir
  local backup_base="$HOME/.claude/backups"
  mkdir -p "$backup_base"

  # Create 7 dirs with valid YYYYMMDD-HHMMSS names (8+6 digits)
  local -a dirs
  dirs=()
  for ts in 20260601-120001 20260602-120002 20260603-120003 20260604-120004 \
            20260605-120005 20260606-120006 20260607-120007; do
    local d="$backup_base/$ts"
    mkdir -p "$d"
    dirs+=("$d")
  done

  # Also create a cast-db file and an ad-hoc snapshot — these must survive
  touch "$backup_base/cast-db-2026-06-01.db"
  mkdir -p "$backup_base/_phase1-backup-manual"

  # Run install (creates one more timestamped dir, total snapshot dirs becomes 8)
  run_install

  # Count surviving timestamp-pattern dirs (macOS-safe: no -regextype)
  local count=0
  while IFS= read -r -d '' d; do
    local dname
    dname="$(basename "$d")"
    if [[ "$dname" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then
      count=$(( count + 1 ))
    fi
  done < <(find "$backup_base" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)

  # Must keep exactly 5 (keep-last-N=5)
  [ "$count" -eq 5 ]

  # cast-db file must survive
  [ -f "$backup_base/cast-db-2026-06-01.db" ]

  # Ad-hoc snapshot must survive
  [ -d "$backup_base/_phase1-backup-manual" ]
}

# =============================================================================
# Hook-ownership sentinel
# =============================================================================

# =============================================================================
# OTEL collector plist — opt-in install (v9 B3)
# =============================================================================

@test "Install: otel-collector plist is installed as dormant (NO launchctl load) on fresh install" {
  if [[ "$(uname)" != "Darwin" ]]; then skip "macOS-only: launchd plist installation"; fi
  # Stub launchctl: record every invocation so we can assert it was NOT called for otel-collector
  local stub_bin
  stub_bin="$(mktemp -d)"
  local call_log="$stub_bin/launchctl-calls.log"
  cat > "$stub_bin/launchctl" <<STUBEOF
#!/bin/bash
# Stub launchctl — records calls, always succeeds
echo "\$@" >> "$call_log"
exit 0
STUBEOF
  chmod +x "$stub_bin/launchctl"

  PATH="$stub_bin:$PATH" CAST_INSTALL_FORCE=1 bash "$REPO_DIR/install.sh" 2>&1

  # Assertion 1: plist file must exist in LaunchAgents
  local plist_dest="$HOME/Library/LaunchAgents/com.cast.otel-collector.plist"
  [ -f "$plist_dest" ] || {
    echo "FAIL: plist not found at $plist_dest" >&2
    return 1
  }

  # Assertion 2: __HOME__ token must be replaced with the real HOME path
  grep -q "__HOME__" "$plist_dest" && {
    echo "FAIL: __HOME__ token not substituted in $plist_dest" >&2
    return 1
  }

  # Assertion 3: install.sh MUST NOT call launchctl load for otel-collector
  # (telemetry is opt-in; activation must go through cast-otel.sh enable only)
  if grep -q "^load .*otel-collector" "$call_log" 2>/dev/null; then
    echo "FAIL: install.sh called launchctl load for otel-collector — consent violation (daemon must be dormant until cast-otel.sh enable)" >&2
    echo "Call log contents:" >&2
    cat "$call_log" >&2
    return 1
  fi

  # Assertion 4: plist must have RunAtLoad=false (dormant by default)
  grep -q "<false/>" "$plist_dest" || {
    echo "FAIL: plist does not contain RunAtLoad=false (dormant default)" >&2
    return 1
  }

  rm -rf "$stub_bin"
}

@test "Install: 50-mcp.json is overwritten on reinstall (CAST-owned fragment — propagates removals)" {
  # First install — seeds 50-mcp.json from repo source
  run_install

  # Simulate a stale fragment containing a dummy MCP server (e.g. pre-github-MCP-drop)
  local mcp_dest="$HOME/.claude/managed-settings.d/50-mcp.json"
  printf '{"mcpServers":{"stale-server":{"command":"never-existed"}}}\n' > "$mcp_dest"

  # Second install — 50-mcp.json must be overwritten with the repo source ({"mcpServers": {}})
  run_install

  # The dummy server must NOT be present — repo's empty mcpServers wins
  if grep -q "stale-server" "$mcp_dest"; then
    echo "FAIL: stale 50-mcp.json was NOT overwritten on reinstall" >&2
    cat "$mcp_dest" >&2
    return 1
  fi
}

@test "Install: 11-deny.json is overwritten on reinstall (CAST-owned fragment — propagates security deny updates)" {
  # First install — seeds 11-deny.json from repo source
  run_install

  local deny_dest="$HOME/.claude/managed-settings.d/11-deny.json"
  [ -f "$deny_dest" ] || { echo "FAIL: 11-deny.json not installed" >&2; return 1; }

  # Simulate a stale fragment missing the model-cap deny entries
  printf '{"permissions":{"deny":["Bash(pkill *)"]}}\n' > "$deny_dest"

  # Verify our stale copy is missing the fable deny
  if grep -q "claude-fable" "$deny_dest"; then
    echo "setup error: stale copy unexpectedly contains claude-fable" >&2
    return 1
  fi

  # Second install — 11-deny.json must be overwritten with full repo source
  run_install

  # The model-cap deny entries must now be present
  if ! grep -q "claude-fable" "$deny_dest"; then
    echo "FAIL: stale 11-deny.json was NOT overwritten on reinstall" >&2
    cat "$deny_dest" >&2
    return 1
  fi
}

@test "Install: 61-sandbox.json is overwritten on reinstall (CAST-owned fragment — propagates sandbox/security config)" {
  # First install — seeds 61-sandbox.json from repo source
  run_install

  local sandbox_dest="$HOME/.claude/managed-settings.d/61-sandbox.json"
  [ -f "$sandbox_dest" ] || { echo "FAIL: 61-sandbox.json not installed" >&2; return 1; }

  # Simulate a stale fragment missing the allowRead allowlist (e.g. pre-2026-07-02 config)
  printf '{"sandbox":{"enabled":true,"filesystem":{"denyRead":["~/.aws/credentials"]}}}\n' > "$sandbox_dest"

  # Verify our stale copy is missing api.anthropic.com (present in repo source)
  if grep -q "api.anthropic.com" "$sandbox_dest"; then
    echo "setup error: stale copy unexpectedly contains api.anthropic.com" >&2
    return 1
  fi

  # Second install — 61-sandbox.json must be overwritten with full repo source
  run_install

  # The repo-source network allowlist entry must now be present
  if ! grep -q "api.anthropic.com" "$sandbox_dest"; then
    echo "FAIL: stale 61-sandbox.json was NOT overwritten on reinstall" >&2
    cat "$sandbox_dest" >&2
    return 1
  fi
}

@test "Install: 12-ask.json is overwritten on reinstall (CAST-owned fragment — propagates ask-gate updates)" {
  # First install — seeds 12-ask.json from repo source
  run_install

  local ask_dest="$HOME/.claude/managed-settings.d/12-ask.json"
  [ -f "$ask_dest" ] || { echo "FAIL: 12-ask.json not installed" >&2; return 1; }

  # Simulate a stale ask-gate missing the Neon rules (the 2026-10-03 failed-to-deploy shape)
  printf '{"permissions":{"ask":["Bash(rm *)"]}}\n' > "$ask_dest"

  # Verify our stale copy is missing the mcp__neon__ ask rules (present in repo source)
  if grep -q "mcp__neon__" "$ask_dest"; then
    echo "setup error: stale copy unexpectedly contains mcp__neon__" >&2
    return 1
  fi

  # Second install — 12-ask.json must be overwritten with full repo source
  run run_install
  assert_success

  # A replaced copy is never silent: the notice names the file ...
  assert_output --partial "Replaced (differed from repo): managed-settings.d/12-ask.json"

  # ... and the stale copy is backed up with its content intact
  local bak
  bak="$(ls "$HOME"/.claude/backups/*/managed-settings.d/12-ask.json 2>/dev/null | head -1)"
  [ -n "$bak" ] || { echo "FAIL: no backup of stale 12-ask.json under ~/.claude/backups" >&2; return 1; }
  grep -q 'Bash(rm \*)' "$bak" || { echo "FAIL: backup lacks the stale marker" >&2; cat "$bak" >&2; return 1; }

  if ! grep -q "mcp__neon__" "$ask_dest"; then
    echo "FAIL: stale 12-ask.json was NOT overwritten on reinstall" >&2
    cat "$ask_dest" >&2
    return 1
  fi
  if ! cmp -s "$REPO_DIR/managed-settings.d/12-ask.json" "$ask_dest"; then
    echo "FAIL: reinstalled 12-ask.json differs from repo source" >&2
    return 1
  fi
}

RETIRED_SCRIPTS="cast-plan-resume-hook.sh cast-task-created-hook.sh cast-teammate-idle-hook.sh cast-task-completed-hook.sh"

# Plant the scripts an older install would have left behind.
plant_retired_scripts() {
  local s
  for s in $RETIRED_SCRIPTS; do
    printf '#!/bin/bash\nexit 0\n' > "$HOME/.claude/scripts/$s"
  done
}

@test "Install: retired 40-hooks-tasks.json fragment is backed up and removed; personal fragment untouched" {
  run_install

  local frag_dir="$HOME/.claude/managed-settings.d"
  local old="$frag_dir/40-hooks-tasks.json"
  local personal="$frag_dir/90-personal-defaults.json"
  printf '%s\n' '{"hooks":{"TaskCreated":[{"hooks":[{"type":"command","command":"bash ~/.claude/scripts/cast-task-created-hook.sh"}]}],"TeammateIdle":[{"hooks":[{"type":"command","command":"bash ~/.claude/scripts/cast-teammate-idle-hook.sh"}]}],"TaskCompleted":[{"hooks":[{"type":"command","command":"bash ~/.claude/scripts/cast-task-completed-hook.sh"}]}]}}' > "$old"
  printf '%s\n' '{"env":{"CAST_PERSONAL_MARKER":"1"}}' > "$personal"
  cp "$personal" "$HOME/personal.orig"
  plant_retired_scripts

  run run_install
  assert_success
  assert_output --partial "Removed retired fragment: managed-settings.d/40-hooks-tasks.json"

  [ ! -e "$old" ] || { echo "FAIL: retired fragment still present" >&2; return 1; }

  local s
  for s in $RETIRED_SCRIPTS; do
    [ ! -e "$HOME/.claude/scripts/$s" ] || { echo "FAIL: retired script $s still present" >&2; return 1; }
  done

  local bak
  bak="$(ls "$HOME"/.claude/backups/*/managed-settings.d/40-hooks-tasks.json 2>/dev/null | head -1)"
  [ -n "$bak" ] || { echo "FAIL: no backup of retired fragment" >&2; return 1; }
  grep -q 'cast-task-created-hook.sh' "$bak"

  cmp -s "$HOME/personal.orig" "$personal" || { echo "FAIL: personal fragment changed" >&2; return 1; }

  run python3 -I -c "
import json, sys
d = json.load(open(sys.argv[1]))
assert d.get('env', {}).get('CAST_PERSONAL_MARKER') == '1', 'personal fragment not merged'
left = {'TaskCreated', 'TeammateIdle', 'TaskCompleted'} & set(d.get('hooks', {}))
assert not left, left
" "$HOME/.claude/settings.json"
  assert_success
}

@test "Install: the retired managed-agents shim is removed from an existing install" {
  run_install
  printf '#!/bin/bash\nexit 0\n' > "$HOME/.claude/scripts/cast-managed-agent.sh"

  run run_install
  assert_success
  [ ! -e "$HOME/.claude/scripts/cast-managed-agent.sh" ] || { echo "FAIL: retired shim still present" >&2; return 1; }
}

@test "Install: a retired script still mentioned in settings.json is kept with a warning" {
  run_install
  plant_retired_scripts
  printf '%s\n' '{"hooks":{"TaskCreated":[{"hooks":[{"type":"command","command":"bash ~/.claude/scripts/cast-task-created-hook.sh"}]}]}}' \
    > "$HOME/.claude/managed-settings.d/90-personal-defaults.json"

  run run_install
  assert_success
  assert_output --partial "Kept retired script cast-task-created-hook.sh"

  [ -f "$HOME/.claude/scripts/cast-task-created-hook.sh" ] || { echo "FAIL: wired script deleted" >&2; return 1; }
  local s
  for s in cast-plan-resume-hook.sh cast-teammate-idle-hook.sh cast-task-completed-hook.sh; do
    [ ! -e "$HOME/.claude/scripts/$s" ] || { echo "FAIL: unwired script $s still present" >&2; return 1; }
  done
}

@test "Install: dangling link at the retired fragment path is removed and the merge succeeds" {
  run_install
  local old="$HOME/.claude/managed-settings.d/40-hooks-tasks.json"
  ln -s "$HOME/no-such-target.json" "$old"

  run run_install
  assert_success
  assert_output --partial "Removed dangling link: managed-settings.d/40-hooks-tasks.json"
  assert_output --partial "Settings merged from fragments"
  [ ! -L "$old" ] || { echo "FAIL: dangling link still present" >&2; return 1; }
}

@test "Install: linked retired fragment is backed up and unlinked; link target untouched" {
  run_install
  local old="$HOME/.claude/managed-settings.d/40-hooks-tasks.json"
  local target="$HOME/linked-fragment.json"
  printf '%s\n' '{"env":{"CAST_LINK_MARKER":"1"}}' > "$target"
  cp "$target" "$HOME/linked.orig"
  ln -s "$target" "$old"

  run run_install
  assert_success
  [ ! -L "$old" ] || { echo "FAIL: link still present" >&2; return 1; }
  cmp -s "$HOME/linked.orig" "$target" || { echo "FAIL: link target changed" >&2; return 1; }
  local bak
  bak="$(ls "$HOME"/.claude/backups/*/managed-settings.d/40-hooks-tasks.json 2>/dev/null | head -1)"
  [ -n "$bak" ] || { echo "FAIL: no backup of linked fragment" >&2; return 1; }
  cmp -s "$HOME/linked.orig" "$bak"
}

@test "Install: a cast.db init failure leaves retired scripts in place" {
  run_install
  plant_retired_scripts
  local blocker="$HOME/blocker"
  : > "$blocker"

  run env CAST_DB_PATH="$blocker/cast.db" CAST_INSTALL_FORCE=1 bash "$REPO_DIR/install.sh"
  assert_failure
  assert_output --partial "cast.db initialization failed"
  local s
  for s in $RETIRED_SCRIPTS; do
    [ -f "$HOME/.claude/scripts/$s" ] || { echo "FAIL: $s deleted before the abort" >&2; return 1; }
  done
}

# Runs install.sh's retired-script loop on its own, against a temp CLAUDE_DIR: a full install
# regenerates settings.json first, so these settings states cannot be reached through it.
run_retired_loop() {
  local harness="$HOME/retired-loop.sh"
  sed -n '/^# Hook scripts retired in v10\.13\.0/,/^done$/p' "$REPO_DIR/install.sh" > "$HOME/retired-loop.body"
  grep -q '^for retired_script in ' "$HOME/retired-loop.body" || { echo "extraction empty" >&2; return 1; }
  grep -q '^done$' "$HOME/retired-loop.body" || { echo "extraction unterminated" >&2; return 1; }
  {
    echo 'set -euo pipefail'
    echo 'warn() { printf "%s\n" "$*"; }'
    cat "$HOME/retired-loop.body"
  } > "$harness"
  CLAUDE_DIR="$HOME/.claude" /bin/bash "$harness" 2>&1
}

@test "Install: retired-script loop keeps a script when settings.json is a dangling link" {
  mkdir -p "$HOME/.claude/scripts"
  plant_retired_scripts
  ln -s "$HOME/no-such-settings.json" "$HOME/.claude/settings.json"

  run run_retired_loop
  assert_success
  local s
  for s in $RETIRED_SCRIPTS; do
    assert_output --partial "Kept retired script $s"
    [ -f "$HOME/.claude/scripts/$s" ] || { echo "FAIL: $s deleted" >&2; return 1; }
  done
}

@test "Install: retired-script loop deletes the scripts when there is no settings.json" {
  mkdir -p "$HOME/.claude/scripts"
  plant_retired_scripts

  run run_retired_loop
  assert_success
  refute_output --partial "Kept retired script"
  local s
  for s in $RETIRED_SCRIPTS; do
    [ ! -e "$HOME/.claude/scripts/$s" ] || { echo "FAIL: $s still present" >&2; return 1; }
  done
}

@test "Install: retired-script loop keeps a script when settings.json is unreadable" {
  [ "$(id -u)" -ne 0 ] || skip "root can read a mode-000 file"
  mkdir -p "$HOME/.claude/scripts"
  plant_retired_scripts
  printf '{}\n' > "$HOME/.claude/settings.json"
  chmod 000 "$HOME/.claude/settings.json"

  run run_retired_loop
  chmod 600 "$HOME/.claude/settings.json"
  assert_success
  local s
  for s in $RETIRED_SCRIPTS; do
    assert_output --partial "Kept retired script $s"
    [ -f "$HOME/.claude/scripts/$s" ] || { echo "FAIL: $s deleted" >&2; return 1; }
  done
}

# Shared body for the "CAST-owned enforcement fragment is replaced on reinstall" tests.
# Args: <fragment filename> <stale JSON> <stale marker grep pattern (fixed string)>
# Asserts: replaced notice, content-intact backup, dest byte-identical to repo source.
assert_owned_fragment_replaced() {
  local name="$1" stale_json="$2" stale_marker="$3"
  local dest="$HOME/.claude/managed-settings.d/$name"

  # First install — seeds the fragment from repo source
  run_install
  [ -f "$dest" ] || { echo "FAIL: $name not installed" >&2; return 1; }

  # Simulate a stale/diverged deployed copy
  printf '%s\n' "$stale_json" > "$dest"
  if cmp -s "$REPO_DIR/managed-settings.d/$name" "$dest"; then
    echo "setup error: stale copy of $name is identical to repo source" >&2
    return 1
  fi

  # Second install — must overwrite with repo source
  run run_install
  assert_success

  # A replaced copy is never silent: the notice names the file ...
  assert_output --partial "Replaced (differed from repo): managed-settings.d/$name"

  # ... and the stale copy is backed up with its content intact
  local bak
  bak="$(ls "$HOME"/.claude/backups/*/managed-settings.d/"$name" 2>/dev/null | head -1)"
  [ -n "$bak" ] || { echo "FAIL: no backup of stale $name under ~/.claude/backups" >&2; return 1; }
  grep -qF -- "$stale_marker" "$bak" || { echo "FAIL: backup of $name lacks the stale marker" >&2; cat "$bak" >&2; return 1; }

  if grep -qF -- "$stale_marker" "$dest"; then
    echo "FAIL: stale $name was NOT overwritten on reinstall" >&2
    cat "$dest" >&2
    return 1
  fi
  if ! cmp -s "$REPO_DIR/managed-settings.d/$name" "$dest"; then
    echo "FAIL: reinstalled $name differs from repo source" >&2
    return 1
  fi
}

@test "Install: 05-behavior.json is overwritten on reinstall (CAST-owned fragment — propagates sandbox.failIfUnavailable)" {
  # Stale copy disables the fail-closed sandbox switch (the shape a repo fix must be able to repair)
  assert_owned_fragment_replaced "05-behavior.json" \
    '{"sandbox":{"failIfUnavailable":false,"staleMarker05":true}}' \
    'staleMarker05'

  # The enforcement value from repo source is what landed
  grep -q '"failIfUnavailable": true' "$HOME/.claude/managed-settings.d/05-behavior.json" || {
    echo "FAIL: reinstalled 05-behavior.json lacks failIfUnavailable: true" >&2
    return 1
  }
}

@test "Install: 10-permissions.json is overwritten on reinstall (CAST-owned fragment — propagates permission allow-list)" {
  assert_owned_fragment_replaced "10-permissions.json" \
    '{"permissions":{"allow":["Bash(echo stale-marker-10)"]}}' \
    'stale-marker-10'
}

@test "Install: identical 05-behavior.json and 10-permissions.json are synced with no Replaced notice or backup" {
  run_install

  run run_install
  assert_success

  local name
  for name in 05-behavior.json 10-permissions.json; do
    # Owned fragments report "Synced", never "Skipped (exists)"
    assert_output --partial "Synced: managed-settings.d/$name"
    refute_output --partial "Replaced (differed from repo): managed-settings.d/$name"
    # No backup is taken when the copies are already identical
    if compgen -G "$HOME/.claude/backups/*/managed-settings.d/$name" >/dev/null; then
      echo "FAIL: unexpected backup of identical $name" >&2
      return 1
    fi
  done
}

@test "Install: a differing repo fragment (00-env.json) is synced with backup; downstream-only fragment untouched" {
  run_install

  local fdir="$HOME/.claude/managed-settings.d"
  local env_dest="$fdir/00-env.json"
  [ -f "$env_dest" ] || { echo "FAIL: 00-env.json not installed" >&2; return 1; }

  # Diverged live copy of a formerly skip-if-exists fragment + downstream-only fragment
  printf '{"env":{"CUSTOM_MARKER":"custom-marker"}}\n' > "$env_dest"
  printf '{"model":"personal-marker"}\n' > "$fdir/90-personal-defaults.json"

  run run_install
  assert_success

  # Overwritten with the repo copy
  cmp -s "$REPO_DIR/managed-settings.d/00-env.json" "$env_dest" || {
    echo "FAIL: 00-env.json not synced to repo copy" >&2
    return 1
  }
  assert_output --partial "Replaced (differed from repo): managed-settings.d/00-env.json"
  assert_output --partial "Synced: managed-settings.d/00-env.json"
  refute_output --partial "Skipped (exists): managed-settings.d/"

  # Prior copy backed up with its old content
  local bak
  bak="$(compgen -G "$HOME/.claude/backups/*/managed-settings.d/00-env.json" | head -1)"
  [ -n "$bak" ] || { echo "FAIL: no backup of 00-env.json" >&2; return 1; }
  grep -q "custom-marker" "$bak" || { echo "FAIL: backup lacks old content" >&2; return 1; }

  # Downstream-only fragment untouched
  [ "$(cat "$fdir/90-personal-defaults.json")" = '{"model":"personal-marker"}' ] || {
    echo "FAIL: 90-personal-defaults.json was modified" >&2
    return 1
  }
}

@test "Install: clean reinstall reports no fragment drift" {
  run_install

  run run_install
  assert_success
  refute_output --partial "Replaced (differed from repo)"
}

@test "Install: creates ~/.claude/config/cast-hook-owner with content 'install.sh'" {
  run_install

  # File must exist
  [ -f "$HOME/.claude/config/cast-hook-owner" ] || {
    echo "File not found: $HOME/.claude/config/cast-hook-owner" >&2
    return 1
  }

  # Content must be exactly 'install.sh\n'
  local content
  content="$(cat "$HOME/.claude/config/cast-hook-owner")"
  [ "$content" = "install.sh" ] || {
    echo "Expected content 'install.sh', got '$content'" >&2
    return 1
  }
}

# =============================================================================
# Telemetry personal overlay: --personal installs 12-otel.json; plain install does NOT
# =============================================================================

@test "Install --personal: copies managed-settings-personal/12-otel.json into managed-settings.d/" {
  if [[ ! -f "$REPO_DIR/managed-settings-personal/12-otel.json" ]]; then
    skip "managed-settings-personal/12-otel.json not present in repo"
  fi

  run_install_personal

  local dest="$HOME/.claude/managed-settings.d/12-otel.json"
  [ -f "$dest" ] || {
    echo "FAIL: 12-otel.json not found in managed-settings.d/ after --personal install" >&2
    return 1
  }

  # Must be valid JSON
  python3 -m json.tool "$dest" >/dev/null 2>&1 || {
    echo "FAIL: $dest is not valid JSON" >&2
    return 1
  }

  # Must contain CLAUDE_CODE_ENABLE_TELEMETRY
  python3 -c "
import json, sys
with open('$dest') as f:
    data = json.load(f)
env = data.get('env', {})
if 'CLAUDE_CODE_ENABLE_TELEMETRY' not in env:
    print('FAIL: CLAUDE_CODE_ENABLE_TELEMETRY missing from 12-otel.json', file=sys.stderr)
    sys.exit(1)
" || return 1
}

@test "Install (no --personal): does NOT copy 12-otel.json into managed-settings.d/" {
  run_install

  local dest="$HOME/.claude/managed-settings.d/12-otel.json"
  [ ! -f "$dest" ] || {
    echo "FAIL: 12-otel.json was copied into managed-settings.d/ by a plain install (no --personal) — consent violation" >&2
    return 1
  }
}

@test "Install (no --personal): 00-env.json contains none of the 6 telemetry keys" {
  run_install

  local fragment="$HOME/.claude/managed-settings.d/00-env.json"
  [ -f "$fragment" ] || {
    echo "FAIL: 00-env.json not found after install" >&2
    return 1
  }

  python3 << PYEOF
import json, sys
TELEMETRY_KEYS = [
    "CLAUDE_CODE_ENABLE_TELEMETRY",
    "OTEL_METRICS_EXPORTER",
    "OTEL_LOGS_EXPORTER",
    "OTEL_EXPORTER_OTLP_PROTOCOL",
    "OTEL_EXPORTER_OTLP_ENDPOINT",
    "DISABLE_TELEMETRY",
]
with open("$fragment") as f:
    data = json.load(f)
env = data.get("env", {})
found = [k for k in TELEMETRY_KEYS if k in env]
if found:
    print(f"FAIL: 00-env.json must not ship telemetry keys, found: {found}", file=sys.stderr)
    sys.exit(1)
PYEOF
}

# =============================================================================
# Config backup safety (commit fe343ab)
# =============================================================================

@test "Install: backs up existing config before overwriting (safety)" {
  # Pre-create a config file with old content
  mkdir -p "$HOME/.claude/config"
  local old_content="old_config_content_v1"
  printf '%s' "$old_content" > "$HOME/.claude/config/egress-policy.json"

  # Run install (which should overwrite the config)
  run_install

  # Verify new config was installed
  [ -f "$HOME/.claude/config/egress-policy.json" ]

  # Verify old config was backed up to .bak
  [ -f "$HOME/.claude/config/egress-policy.json.bak" ]

  # Verify backup contains the old content
  local backup_content
  backup_content="$(cat "$HOME/.claude/config/egress-policy.json.bak")"
  [ "$backup_content" = "$old_content" ]

  # Verify new config is different from old
  local new_content
  new_content="$(cat "$HOME/.claude/config/egress-policy.json")"
  [ "$new_content" != "$old_content" ]
}

@test "install aborts when sqlite3 is missing, before deploying anything" {
  # PATH of symlinks to the basics only -- deliberately NO sqlite3 (macOS ships /usr/bin/sqlite3,
  # so PATH can't just be trimmed). Absolute /bin/bash so the shell itself resolves regardless.
  local bindir="$BATS_TEST_TMPDIR/nosqlite-bin" t p
  mkdir -p "$bindir"
  for t in python3 git cat dirname basename date tr sed awk grep ls mkdir rm cp mv chmod find sort uniq wc head tail cut env readlink uname id whoami printf test stat shasum xargs mktemp ln touch diff tee sleep; do
    p="$(command -v "$t" 2>/dev/null || true)"
    case "$p" in /*) ln -sf "$p" "$bindir/$t" ;; esac
  done
  [ ! -e "$bindir/sqlite3" ]

  run env PATH="$bindir" CAST_INSTALL_FORCE=1 /bin/bash "$REPO_DIR/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"sqlite3 not found"* ]]
  [ ! -e "$HOME/.claude/agents" ]
}

@test "install aborts non-zero when cast.db initialization fails (fail closed)" {
  # CAST_DB_PATH under a regular FILE: cast-db-init.sh's `mkdir -p "$(dirname "$DB_PATH")"` fails,
  # so init exits non-zero. Isolated temp HOME (setup_temp_home) -- nothing real is touched.
  local blocker="$BATS_TEST_TMPDIR/blocker"
  : > "$blocker"

  run env CAST_DB_PATH="$blocker/cast.db" CAST_INSTALL_FORCE=1 bash "$REPO_DIR/install.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"cast.db initialization failed"* ]]
  [[ "$output" == *"Install is partial"* ]]
  # The injected cause (init's own mkdir failure) must surface from the captured stderr tail.
  [[ "$output" == *"mkdir"* ]]
  [[ "$output" != *"Installation complete"* ]]
  # Aborted before settings were regenerated / hooks wired.
  [ ! -e "$HOME/.claude/settings.json" ]
}

# --- v10.3.2 leftovers: install.sh Low findings (b) PATH trailing slash, (a) newline filenames ---

@test "PATH note: LOCAL_BIN with a trailing slash in PATH does not warn 'not in your PATH'" {
  PATH="$HOME/.local/bin/:$PATH" run_install > "$BATS_TEST_TMPDIR/path.out"
  grep -q "Installation complete" "$BATS_TEST_TMPDIR/path.out"
  run grep -c "is not in your PATH" "$BATS_TEST_TMPDIR/path.out"
  [ "$output" = "0" ]
}

@test "Unmanaged scan: a filename containing a newline is one entry, not bogus split names" {
  mkdir -p "$HOME/.claude/scripts"
  : > "$HOME/.claude/scripts/zz-nl-aaa"$'\n'"zz-nl-bbb"
  run_install > "$BATS_TEST_TMPDIR/nl.out"
  grep -q "Installation complete" "$BATS_TEST_TMPDIR/nl.out"
  # The split half must never be reported as its own file.
  run grep -c "UNMANAGED file in ~/.claude/scripts: zz-nl-bbb" "$BATS_TEST_TMPDIR/nl.out"
  [ "$output" = "0" ]
  # The real (single) entry is reported once (sanitized name keeps the zz-nl-aaa prefix).
  run grep -c "UNMANAGED file in ~/.claude/scripts: zz-nl-aaa" "$BATS_TEST_TMPDIR/nl.out"
  [ "$output" = "1" ]
}

@test "Unmanaged scan: a symlinked ~/.claude/scripts root is still scanned" {
  local real="$BATS_TEST_TMPDIR/real-scripts"
  mkdir -p "$real" "$HOME/.claude"
  : > "$real/zz-symlink-leftover.sh"
  ln -s "$real" "$HOME/.claude/scripts"
  run_install > "$BATS_TEST_TMPDIR/sl.out"
  grep -q "Installation complete" "$BATS_TEST_TMPDIR/sl.out"
  [ -L "$HOME/.claude/scripts" ]
  run grep -c "UNMANAGED file in ~/.claude/scripts: zz-symlink-leftover.sh" "$BATS_TEST_TMPDIR/sl.out"
  [ "$output" = "1" ]
}

# =============================================================================
# Settings merge: saved modelSettings, visible warnings, retired recost script
# =============================================================================

@test "Install: saved modelSettings survive and the retired recost script is removed" {
  mkdir -p "$HOME/.claude/scripts"
  echo '{"modelSettings": {"claude-opus-5-5": {"effortLevel": "high"}}}' > "$HOME/.claude/settings.json"
  echo stale > "$HOME/.claude/scripts/cast-recost-agent-runs.py"

  run run_install
  assert_success
  assert_output --partial "[cast-merge-settings] merged "
  assert_output --partial "Settings merged from fragments"
  refute_output --partial "[cast-merge-settings] WARNING"
  [ ! -e "$HOME/.claude/scripts/cast-recost-agent-runs.py" ]
  run python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))
print(d["modelSettings"]["claude-opus-5-5"]["effortLevel"])' "$HOME/.claude/settings.json"
  assert_output "high"
}

@test "Install: malformed saved modelSettings prints a visible warning and install succeeds" {
  mkdir -p "$HOME/.claude"
  echo '{"modelSettings": "high"}' > "$HOME/.claude/settings.json"

  run run_install
  assert_success
  assert_output --partial "[cast-merge-settings] WARNING"
  assert_output --partial "[cast-merge-settings] merged "
  assert_output --partial "Settings merged from fragments"
}
