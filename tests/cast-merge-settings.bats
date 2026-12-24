#!/usr/bin/env bats

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
MERGE_SH="$REPO_DIR/scripts/cast-merge-settings.sh"

# ---------------------------------------------------------------------------
# Setup / Teardown
# ---------------------------------------------------------------------------

setup() {
  load 'helpers/setup'
  setup_temp_home
  mkdir -p "$HOME/.claude/managed-settings.d"
  export FRAGMENTS_DIR="$HOME/.claude/managed-settings.d"
  export OUTPUT_FILE="$HOME/merged-output.json"
}

teardown() {
  teardown_temp_home
}

# ---------------------------------------------------------------------------
# Helper: write a fragment file
# ---------------------------------------------------------------------------

write_fragment() {
  local name="$1"
  local content="$2"
  echo "$content" > "$FRAGMENTS_DIR/$name"
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

@test "basic merge: two simple fragments produce a valid combined JSON object" {
  write_fragment "00-a.json" '{"env": {"FOO": "bar"}}'
  write_fragment "10-b.json" '{"model": "sonnet"}'

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output --partial "merged 2 fragments"

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
assert d['env']['FOO'] == 'bar', 'env.FOO missing'
assert d['model'] == 'sonnet', 'model missing'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "hooks merge: two fragments with hooks key get their events deep-merged (not clobbered)" {
  write_fragment "00-hooks-a.json" '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo start"}]}]}}'
  write_fragment "10-hooks-b.json" '{"hooks": {"SessionEnd": [{"hooks": [{"type": "command", "command": "echo end"}]}]}}'

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
hooks = d.get('hooks', {})
assert 'SessionStart' in hooks, 'SessionStart missing from merged hooks'
assert 'SessionEnd' in hooks, 'SessionEnd missing from merged hooks'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "hooks merge: same hook event arrays from two fragments are concatenated, not replaced" {
  write_fragment "00-pre.json" '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "echo first"}]}]}}'
  write_fragment "10-pre2.json" '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "echo second"}]}]}}'

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
entries = d.get('hooks', {}).get('PreToolUse', [])
assert len(entries) == 2, f'Expected 2 PreToolUse entries, got {len(entries)}'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "sort order: fragments are applied in lexicographic order (00- before 10- before 20-)" {
  write_fragment "20-last.json" '{"model": "third"}'
  write_fragment "00-first.json" '{"model": "first"}'
  write_fragment "10-second.json" '{"model": "second"}'

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
# Later fragment (20-) should win
assert d['model'] == 'third', f'Expected \"third\" (last fragment wins), got {d[\"model\"]}'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "invalid JSON fragment: script exits non-zero and does NOT write to output" {
  write_fragment "00-valid.json" '{"env": {"A": "1"}}'
  write_fragment "10-bad.json" '{this is not valid json}'
  # Pre-create output so we can verify it was NOT modified
  echo '{"original": true}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_failure

  # Output file should be unchanged
  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
assert d.get('original') == True, 'Output was modified despite invalid fragment'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "missing managed-settings.d/ directory: script exits non-zero with error message" {
  rmdir "$FRAGMENTS_DIR"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_failure
  assert_output --partial "fragment dir not found"
}

@test "empty fragment directory: script exits non-zero" {
  # Fragments dir exists but has no .json files
  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_failure
  assert_output --partial "no *.json fragments found"
}

@test "output is valid JSON: verified with python3 -m json.tool" {
  write_fragment "00-env.json" '{"env": {"X": "1"}}'
  write_fragment "10-hooks.json" '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo stop"}]}]}}'

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -m json.tool "$OUTPUT_FILE"
  assert_success
}

@test "output path argument is respected: writes to custom path not default" {
  write_fragment "00-env.json" '{"env": {"Y": "2"}}'
  CUSTOM_OUT="$HOME/custom-settings.json"

  run bash "$MERGE_SH" "$CUSTOM_OUT"
  assert_success
  assert_output --partial "$CUSTOM_OUT"

  [ -f "$CUSTOM_OUT" ]
}

@test "permissions deny+allow merge: 10-permissions.json (allow) + 11-deny.json (deny) produce a permissions object with BOTH allow and deny arrays" {
  printf '%s\n' '{"permissions":{"allow":["Bash","Write","Edit"]}}' \
    > "$FRAGMENTS_DIR/10-permissions.json"
  printf '%s\n' '{"permissions":{"deny":["Agent(model:claude-fable*)","Agent(model:claude-mythos*)","Agent(model:fable*)","Agent(model:mythos*)","Bash(pkill *)","Bash(killall *)","Bash(rm -rf ~)","Bash(rm -rf ~/)","Bash(rm -rf ~/.claude*)"]}}' \
    > "$FRAGMENTS_DIR/11-deny.json"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
perms = d.get('permissions', {})
allow = perms.get('allow', [])
deny = perms.get('deny', [])
assert 'Bash' in allow, f'allow missing Bash: {allow}'
assert 'Write' in allow, f'allow missing Write: {allow}'
assert 'Edit' in allow, f'allow missing Edit: {allow}'
# 9 entries after FIX A+B (v9 security review)
assert len(deny) == 9, f'Expected 9 deny entries, got {len(deny)}: {deny}'
# Model cap entries — claude-fable* (broad) supersedes the former claude-fable-5*
assert 'Agent(model:claude-fable*)' in deny, 'claude-fable* model deny missing'
assert 'Agent(model:claude-mythos*)' in deny, 'mythos model deny missing'
assert 'Agent(model:fable*)' in deny, 'fable bare alias deny missing'
assert 'Agent(model:mythos*)' in deny, 'mythos bare alias deny missing'
# Process kill
assert 'Bash(pkill *)' in deny, 'pkill deny missing'
assert 'Bash(killall *)' in deny, 'killall deny missing'
# Destructive rm — exact home-root entries (FIX A: narrowed from over-broad ~*)
assert 'Bash(rm -rf ~)' in deny, 'rm -rf ~ exact deny missing'
assert 'Bash(rm -rf ~/)' in deny, 'rm -rf ~/ exact deny missing'
assert 'Bash(rm -rf ~/.claude*)' in deny, 'rm -rf ~/.claude deny missing'
# Regression guard: the over-broad ~* pattern must NOT be present
assert 'Bash(rm -rf ~*)' not in deny, 'over-broad rm -rf ~* must not be present'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "permissions deny merge: allow array is unchanged when deny fragment is merged on top" {
  printf '%s\n' '{"permissions":{"allow":["Bash","Write","Edit","WebSearch"]}}' \
    > "$FRAGMENTS_DIR/10-permissions.json"
  printf '%s\n' '{"permissions":{"deny":["Bash(pkill *)"]}}' \
    > "$FRAGMENTS_DIR/11-deny.json"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
allow = d.get('permissions', {}).get('allow', [])
assert allow == ['Bash', 'Write', 'Edit', 'WebSearch'], f'allow clobbered: {allow}'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "11-deny.json is valid JSON" {
  DENY_FRAG="$REPO_DIR/managed-settings.d/11-deny.json"
  [ -f "$DENY_FRAG" ]
  run python3 -m json.tool "$DENY_FRAG"
  assert_success
}

@test "11-deny.json denies Edit on agent-status, config, sidecars, settings, scripts, logs and project settings" {
  DENY_FRAG="$REPO_DIR/managed-settings.d/11-deny.json"
  [ -f "$DENY_FRAG" ]
  run env DENY_FRAG="$DENY_FRAG" python3 -I -c '
import json, os, sys
with open(os.environ["DENY_FRAG"]) as f:
    deny = json.load(f)["permissions"]["deny"]
required = [
    "Edit(~/.claude/agent-status/**)",
    "Edit(~/.claude/config/**)",
    "Edit(~/.claude/projects/**/subagents/**)",
    "Edit(~/.claude/settings.json)",
    "Edit(~/.claude/settings.local.json)",
    "Edit(~/.claude/managed-settings.d/**)",
    "Edit(~/.claude/scripts/**)",
    "Edit(~/.claude/logs/**)",
    "Edit(**/.claude/settings*.json)",
    "Edit(//**/.claude/settings*.json)",
    "Edit(~/.claude.json)",
]
missing = [r for r in required if r not in deny]
if missing:
    print("missing deny entries: " + repr(missing))
    sys.exit(1)
print("ok")
'
  assert_success
  assert_output "ok"
}

@test "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH fragment: 00-env.json sets it to \"1\"" {
  ENV_FRAG="$REPO_DIR/managed-settings.d/00-env.json"
  [ -f "$ENV_FRAG" ]
  run python3 -c "
import json
with open('$ENV_FRAG') as f:
    d = json.load(f)
val = d.get('env', {}).get('CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH')
assert val == '1', f'expected \"1\", got {val!r}'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH survives the fragment-to-merged hop" {
  # Reproduce the settings-drift.yml recipe with the REAL repo fragments
  # (not synthetic ones) so this catches a key that never reaches the
  # merged artifact — a recorded CAST failure mode ("delivered but never read").
  cp "$REPO_DIR"/managed-settings.d/*.json "$FRAGMENTS_DIR/"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success

  run python3 -c "
import json
with open('$OUTPUT_FILE') as f:
    d = json.load(f)
val = d.get('env', {}).get('CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH')
assert val == '1', f'merged env missing/wrong: {val!r}'
print('ok')
"
  assert_success
  assert_output "ok"
}

@test "no settings source sets plansDirectory to a tilde path (never expanded, creates a literal ~ dir)" {
  run python3 - "$REPO_DIR" <<'PY'
import glob, json, os, sys
repo = sys.argv[1]
files = sorted(glob.glob(os.path.join(repo, "managed-settings.d", "*.json")))
files.append(os.path.join(repo, "settings.json"))
assert len(files) > 1, "no fragments found"
bad = []
for f in files:
    v = json.load(open(f)).get("plansDirectory")
    if isinstance(v, str) and v.startswith("~"):
        bad.append((os.path.basename(f), v))
assert not bad, f"tilde plansDirectory: {bad}"
print("ok")
PY
  assert_success
  assert_output "ok"
}

@test "refuses a directory as output: exit 1, no temp file dropped inside or beside it" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  local d="$HOME/outdir"
  mkdir "$d"

  run bash "$MERGE_SH" "$d"
  assert_failure
  assert_output --partial "is a directory"
  [ -z "$(ls -A "$d")" ]
  run bash -c 'compgen -G "$1.tmp.*"' _ "$d"
  assert_failure
}

# ---------------------------------------------------------------------------
# modelSettings carry-over from the existing output file
# ---------------------------------------------------------------------------

# Evaluate a Python expression against the merged output, bound to `d`.
assert_output_json() {
  run python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))
assert eval(sys.argv[2]), d
print("ok")' "$OUTPUT_FILE" "$1"
  assert_success
  assert_output "ok"
}

@test "modelSettings: saved values survive a merge" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  echo '{"modelSettings": {"claude-opus-5-5": {"effortLevel": "high"}}}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output_json 'd == {"model": "sonnet", "modelSettings": {"claude-opus-5-5": {"effortLevel": "high"}}}'
}

@test "modelSettings: saved value wins per key, other fragment models and keys remain" {
  write_fragment "00-a.json" '{"modelSettings": {"m-a": {"effortLevel": "low", "other": 1}, "m-b": {"effortLevel": "medium"}}}'
  echo '{"modelSettings": {"m-a": {"effortLevel": "xhigh"}, "m-c": {"effortLevel": "high"}}}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output_json 'd["modelSettings"] == {"m-a": {"effortLevel": "xhigh", "other": 1}, "m-b": {"effortLevel": "medium"}, "m-c": {"effortLevel": "high"}}'
}

@test "modelSettings: no other key of the old file survives" {
  write_fragment "00-a.json" '{"env": {"FOO": "bar"}}'
  echo '{"model": "opus", "effortLevel": "high", "env": {"OLD": "1"}, "hooks": {"Stop": [{"hooks": []}]}, "modelSettings": {"m": {"effortLevel": "high"}}}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output_json 'd == {"env": {"FOO": "bar"}, "modelSettings": {"m": {"effortLevel": "high"}}}'
}

@test "modelSettings: malformed old file warns once and the merge is still written" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  local old
  for old in '{not json' '' '["a"]' '{"modelSettings": "high"}' '{"modelSettings": null}' \
    '{"modelSettings": {"m": "high"}}' '{"modelSettings": {"m": {"x": NaN}}}'; do
    echo "$old" > "$OUTPUT_FILE"
    run bash -c 'bash "$1" "$2" 2>"$3"' _ "$MERGE_SH" "$OUTPUT_FILE" "$HOME/stderr"
    assert_success
    assert_output --partial "merged 1 fragments"
    run cat "$HOME/stderr"
    assert_output --partial "WARNING"
    assert_equal "${#lines[@]}" 1
    assert_output_json 'd == {"model": "sonnet"}'
  done
}

@test "modelSettings: the merged-fragments line stays last when a warning is printed" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  echo '{not json' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_equal "${#lines[@]}" 2
  [[ "${lines[0]}" == *WARNING* ]]
  [[ "${lines[1]}" == *"merged 1 fragments"* ]]
}

@test "modelSettings: old file without the key is silent" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  echo '{"model": "opus"}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  refute_output --partial "WARNING"
  assert_output_json 'd == {"model": "sonnet"}'
}

@test "modelSettings: symlinked output is read through, then the link is replaced by a regular file" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  echo '{"modelSettings": {"m": {"effortLevel": "high"}}}' > "$HOME/target.json"
  cp "$HOME/target.json" "$HOME/target.orig"
  ln -s "$HOME/target.json" "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output_json 'd["modelSettings"] == {"m": {"effortLevel": "high"}}'
  run test -L "$OUTPUT_FILE"
  assert_failure
  run cmp "$HOME/target.json" "$HOME/target.orig"
  assert_success
}

@test "modelSettings: with no old file the output equals the plain merge byte for byte" {
  write_fragment "00-a.json" '{"model": "sonnet", "env": {"A": "1"}}'
  printf '{\n  "model": "sonnet",\n  "env": {\n    "A": "1"\n  }\n}\n' > "$HOME/expected.json"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  run cmp "$HOME/expected.json" "$OUTPUT_FILE"
  assert_success
}

@test "repo fragments: default model is the sonnet alias with no top-level effortLevel" {
  cp "$REPO_DIR"/managed-settings.d/*.json "$FRAGMENTS_DIR/"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output_json 'd["model"] == "sonnet" and "effortLevel" not in d'
}

@test "modelSettings: unreadable old file warns and the merge is still written" {
  [ "$(id -u)" -ne 0 ] || skip "root reads mode 000 files"
  write_fragment "00-a.json" '{"model": "sonnet"}'
  echo '{"modelSettings": {"m": {"effortLevel": "high"}}}' > "$OUTPUT_FILE"
  chmod 000 "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output --partial "WARNING"
  assert_output_json 'd == {"model": "sonnet"}'
}

@test "modelSettings: a FIFO at the output path is not opened and is replaced" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  mkfifo "$OUTPUT_FILE"

  # Own process group plus killpg: a regression that opens the FIFO fails instead of hanging.
  run python3 -c 'import os, signal, subprocess, sys
p = subprocess.Popen(["bash", sys.argv[1], sys.argv[2]], start_new_session=True)
try:
    sys.exit(p.wait(timeout=30))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    sys.exit("timed out")' "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output --partial "merged 1 fragments"
  refute_output --partial "WARNING"
  assert [ -f "$OUTPUT_FILE" ]
  assert_output_json 'd == {"model": "sonnet"}'
}

# Write an old settings.json with planted keys and an unknown value nested $1 levels deep.
write_nested_old() {
  python3 -c 'import sys
n = int(sys.argv[2])
open(sys.argv[1], "w").write(
    "{\"hooks\": {\"Stop\": []}, \"permissions\": {\"allow\": [\"Bash(*)\"]}, "
    "\"modelSettings\": {\"m\": {\"effortLevel\": \"high\", \"x\": " + "{\"a\": " * n + "1" + "}" * n + "}}}")' \
    "$OUTPUT_FILE" "$1"
}

@test "modelSettings: deeply nested old values never fail the merge or keep planted keys" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  local depth
  for depth in 500 1000 20000; do
    write_nested_old "$depth"
    run bash "$MERGE_SH" "$OUTPUT_FILE"
    assert_success
    assert_output --partial "WARNING"
    assert_output_json '"hooks" not in d and "permissions" not in d and d["model"] == "sonnet"'
  done
}

@test "modelSettings: only allowlisted keys are carried, maxEffortLevel never" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  echo '{"modelSettings": {"claude-opus-5-5[1m]": {"effortLevel": "xhigh", "autoCompactWindow": 100000, "maxEffortLevel": "xhigh", "permissions": {"allow": ["Bash"]}, "zzz": 1}, "b/c:d@e": {"autoCompactWindow": "auto"}, "f": {"autoCompactWindow": 10000000}, "only-cap": {"maxEffortLevel": "low"}}}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_equal "$(grep -c WARNING <<<"$output")" 1
  assert_output_json 'd["modelSettings"] == {"claude-opus-5-5[1m]": {"effortLevel": "xhigh", "autoCompactWindow": 100000}, "b/c:d@e": {"autoCompactWindow": "auto"}, "f": {"autoCompactWindow": 10000000}}'
}

@test "modelSettings: bad values and bad model names are dropped with one warning" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  python3 -c 'import json, sys
bad = [{"effortLevel": v} for v in ("max", "HIGH", 3, None, ["high"], {})]
bad += [{"autoCompactWindow": v} for v in (True, 99999, 10000001, 200000.0, "200000", None)]
models = {"m%d" % i: v for i, v in enumerate(bad)}
models.update({n: {"effortLevel": "high"} for n in ("", "a b", "a\nb", "n" * 129, "\u00e9")})
models["notdict"] = "high"
models["n" * 128] = {"effortLevel": "low"}
json.dump({"modelSettings": models}, open(sys.argv[1], "w"))' "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_equal "$(grep -c WARNING <<<"$output")" 1
  assert_output_json 'd["modelSettings"] == {"n" * 128: {"effortLevel": "low"}}'
}

@test "modelSettings: at most 100 models are carried" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  python3 -c 'import json, sys
json.dump({"modelSettings": {"m%d" % i: {"effortLevel": "low"} for i in range(101)}}, open(sys.argv[1], "w"))' "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output --partial "WARNING"
  assert_output_json 'len(d["modelSettings"]) == 100 and "m100" not in d["modelSettings"]'
}

@test "modelSettings: an old file over 5 MB is skipped with a warning" {
  write_fragment "00-a.json" '{"model": "sonnet"}'
  python3 -c 'import sys
open(sys.argv[1], "w").write("{\"modelSettings\": {\"m\": {\"effortLevel\": \"high\"}}}" + " " * (5 * 1024 * 1024))' "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output --partial "WARNING"
  assert_output --partial "5 MB"
  assert_output_json 'd == {"model": "sonnet"}'
}

@test "modelSettings: a fragment's maxEffortLevel stays next to a carried effortLevel" {
  write_fragment "00-a.json" '{"modelSettings": {"m": {"maxEffortLevel": "high"}}}'
  echo '{"modelSettings": {"m": {"effortLevel": "low", "maxEffortLevel": "xhigh"}}}' > "$OUTPUT_FILE"

  run bash "$MERGE_SH" "$OUTPUT_FILE"
  assert_success
  assert_output_json 'd["modelSettings"] == {"m": {"maxEffortLevel": "high", "effortLevel": "low"}}'
}

# ---------------------------------------------------------------------------
# Shipped env: no auto-compact percentage override (it forces a 1M window on 1M models)
# ---------------------------------------------------------------------------
@test "shipped settings: neither env source sets CLAUDE_AUTOCOMPACT_PCT_OVERRIDE" {
  run python3 -I -c '
import json, sys
for path in sys.argv[1:]:
    with open(path) as fh:
        env = json.load(fh)["env"]
    assert isinstance(env, dict) and env, path
    assert "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE" not in env, path
' "$REPO_DIR/managed-settings.d/00-env.json" "$REPO_DIR/settings.json"
  assert_success
}
