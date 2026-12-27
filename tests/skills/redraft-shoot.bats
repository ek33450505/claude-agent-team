#!/usr/bin/env bats
# tests/skills/redraft-shoot.bats
# Tests for skills/redraft/shoot.mjs against a stub Playwright (CI has none).
# Writes only under $BATS_TEST_TMPDIR; HOME is pointed there too.

load '../test_helper/bats-support/load'
load '../test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
SHOOT="$REPO_DIR/skills/redraft/shoot.mjs"
URL="http://example.invalid/"

setup() {
  command -v node >/dev/null 2>&1 || skip "node not installed"
  export HOME="$BATS_TEST_TMPDIR/home"
  unset NODE_PATH
  export STUB_LOG="$BATS_TEST_TMPDIR/calls.log"
  PROJ="$BATS_TEST_TMPDIR/proj"
  OUT="$BATS_TEST_TMPDIR/out"
  local mod="$PROJ/node_modules/@playwright/test"
  mkdir -p "$HOME" "$mod"
  echo '{"name":"@playwright/test","main":"index.js"}' > "$mod/package.json"
  cat > "$mod/index.js" <<'JS'
// Stub Playwright: logs calls and drives the route handler with fake requests.
const fs = require('fs');
const log = (line) => fs.appendFileSync(process.env.STUB_LOG, line + '\n');
const height = Number(process.env.STUB_HEIGHT || 900);
const count = Number(process.env.STUB_COUNT ?? 1);
const shot = async ({ path }) => fs.writeFileSync(path, 'png');

// STUB_RENDERER: unset or "none" means no WebGL, "throw" breaks getContext, any
// other value is the unmasked renderer name. STUB_MASKED=1 hides the debug extension.
function webgl(type) {
  const name = process.env.STUB_RENDERER;
  if (name === 'throw') throw new Error('canvas broke');
  if (type !== 'webgl' || !name || name === 'none') return null;
  const debug = process.env.STUB_MASKED === '1' ? null : { UNMASKED_RENDERER_WEBGL: 37446 };
  return {
    RENDERER: 7937,
    getExtension: (ext) =>
      ext === 'WEBGL_debug_renderer_info' ? debug : { loseContext: () => log('context lost') },
    getParameter: (key) => ({ 37446: name, 7937: 'masked renderer' })[key],
  };
}

function newPage(options, state) {
  const view = options.viewport;
  // STUB_WIDE: what chromium reports for a 760px table on a 390x844 phone.
  const wide = process.env.STUB_WIDE === '1';
  // STUB_LATE: a mobile layout that widens only once the page has been scrolled.
  const late = process.env.STUB_LATE === '1';
  const zoom = wide && options.isMobile ? 2 : 1;
  const inner = { w: view.width * zoom, h: view.height * zoom };
  const extent = wide ? { w: 780, h: options.isMobile ? 1688 : 958 } : { w: view.width, h: height };
  if (late) extent.h = options.isMobile ? 3000 : 958;
  // STUB_INNER: the document stands still and one box scrolls 5000px of content.
  // "big" fills the screen, "small" is a 300x200 code block, "tall" is 1.4 screens
  // high and "offside" hangs off the right edge. STUB_TOP: the panel starts that far
  // down, as with a body margin, until it is scrolled into view.
  const boxes = [];
  if (process.env.STUB_INNER) {
    const kind = process.env.STUB_INNER;
    const w = kind === 'small' ? 300 : view.width;
    const h = { big: view.height, small: 200, tall: view.height * 1.4, offside: view.height }[kind];
    const left = kind === 'offside' ? 100 : 0;
    let top = Number(process.env.STUB_TOP || 0);
    if (!process.env.STUB_HEIGHT) extent.h = view.height;
    boxes.push({
      scrollTop: 0, scrollHeight: 5000, clientHeight: h, isConnected: true,
      scrollIntoView() { top = 0; },
      getBoundingClientRect: () => ({ left, top, right: left + w, bottom: top + h }),
      scrollTo({ top }) { this.scrollTop = Math.max(0, Math.min(top, 5000 - h)); },
    });
  }
  const win = {};
  const meta = process.env.STUB_META ?? 'width=device-width, initial-scale=1';
  let scrollY = 0;
  const scrollTo = ({ top }) => {
    if (late && options.isMobile && top > 0) {
      Object.assign(inner, { w: 780, h: 1688 });
      extent.w = 780;
    }
    if (process.env.STUB_STUCK !== '1') scrollY = Math.max(0, Math.min(top, extent.h - inner.h));
  };
  return {
    on() {},
    viewportSize: () => view,
    async goto() {
      for (const method of ['GET', 'HEAD', 'POST', 'PUT']) {
        await state.handler({
          request: () => ({ method: () => method }),
          continue: async () => log(`continue ${method}`),
          abort: async () => log(`abort ${method}`),
        });
      }
      return { status: () => Number(process.env.STUB_STATUS || 200) };
    },
    async evaluate(fn, arg) {
      globalThis.window = Object.assign(win, { scrollTo, scrollY, innerHeight: inner.h, innerWidth: inner.w });
      globalThis.getComputedStyle = () => ({ overflowY: 'auto', visibility: 'visible' });
      globalThis.document = {
        documentElement: { scrollHeight: extent.h, scrollWidth: extent.w },
        querySelector: () => (meta ? { content: meta } : null),
        querySelectorAll: () => boxes,
        createElement: () => ({ getContext: webgl }),
      };
      return fn(arg);
    },
    async waitForTimeout() {},
    async waitForSelector() {
      if (process.env.STUB_NO_WAIT === '1') throw new Error('waitForSelector: Timeout 30000ms exceeded');
    },
    async setContent() {},
    screenshot: shot,
    locator: () => ({
      count: async () => count,
      first: () => ({ scrollIntoViewIfNeeded: async () => {}, screenshot: shot }),
    }),
  };
}

const browser = (name) => ({
  async launch(...args) {
    log(`launch ${name}`);
    if (args.length) log(`args ${JSON.stringify(args)}`);
    return {
      async newContext(options) {
        log(`context ${JSON.stringify(options)}`);
        const state = {};
        return {
          route: async (pattern, handler) => { state.handler = handler; },
          newPage: async () => newPage(options, state),
          close: async () => {},
        };
      },
      close: async () => log('closed'),
    };
  },
});

module.exports = { chromium: browser('chromium'), firefox: browser('firefox'), webkit: browser('webkit') };
JS
}

shoot() {
  run node "$SHOOT" "$@" --playwright "$PROJ"
}

# Usage errors: exit 2, a message, no browser and no outDir.
assert_usage_error() {
  assert_failure 2
  assert_output --partial "shoot:"
  [ ! -e "$OUT" ]
  [ ! -e "$STUB_LOG" ]
}

@test "usage: missing outDir" {
  shoot --url "$URL"
  assert_usage_error
}

@test "usage: missing --url" {
  shoot "$OUT"
  assert_usage_error
}

@test "usage: unknown option" {
  shoot "$OUT" --url "$URL" --nope x
  assert_usage_error
}

@test "usage: unknown preset" {
  shoot "$OUT" --url "$URL" --presets desktop,watch
  assert_usage_error
}

@test "usage: unknown browser" {
  shoot "$OUT" --url "$URL" --browser lynx
  assert_usage_error
}

@test "usage: option without a value" {
  run node "$SHOOT" "$OUT" --playwright "$PROJ" --url
  assert_usage_error
}

@test "usage: URL scheme not allowed" {
  shoot "$OUT" --url "javascript:alert(1)"
  assert_usage_error
}

@test "usage: settle not a non-negative integer" {
  shoot "$OUT" --url "$URL" --settle -5
  assert_usage_error
  shoot "$OUT" --url "$URL" --settle 1.5
  assert_usage_error
}

@test "no Playwright found: exit 2 with the hint" {
  mkdir "$BATS_TEST_TMPDIR/bare"
  run node "$SHOOT" "$OUT" --url "$URL" --playwright "$BATS_TEST_TMPDIR/bare"
  assert_failure 2
  assert_output --partial "no Playwright found"
  assert_output --partial "$BATS_TEST_TMPDIR/bare"
  assert_output --partial "--playwright <dir>"
  [ ! -e "$OUT" ]
}

@test "Playwright is resolved from the current directory by default" {
  cd "$PROJ"
  run node "$SHOOT" "$OUT" --url "$URL" --presets desktop
  assert_success
}

@test "non-empty outDir is refused and left unchanged" {
  mkdir "$OUT"
  echo "before picture" > "$OUT/desktop-01.png"
  shoot "$OUT" --url "$URL"
  assert_failure 2
  assert_output --partial "not empty"
  run cat "$OUT/desktop-01.png"
  assert_output "before picture"
  [ "$(ls "$OUT")" = "desktop-01.png" ]
  [ ! -e "$STUB_LOG" ]
}

@test "GET and HEAD continue, POST and PUT are aborted and counted" {
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"abortedRequests":2'
  run grep -E '^(continue|abort) ' "$STUB_LOG"
  assert_output "continue GET
continue HEAD
abort POST
abort PUT"
}

@test "default presets each write shots and a contact sheet" {
  shoot "$OUT" --url "$URL"
  assert_success
  for preset in desktop laptop phone small; do
    [ -f "$OUT/$preset-01.png" ]
    [ -f "$OUT/sheet-$preset.png" ]
  done
  run grep -c '"serviceWorkers":"block"' "$STUB_LOG"
  assert_output "4"
}

@test "HTTP 500 gives exit 1 and ok:false, and later presets still run" {
  export STUB_STATUS=500
  shoot "$OUT" --url "$URL" --presets desktop,phone
  assert_failure 1
  assert_output --partial '"preset":"desktop","ok":false,"status":500'
  assert_output --partial '"preset":"phone","ok":false'
  run tail -n 1 "$STUB_LOG"
  assert_output "closed"
}

@test "selector mode writes element and context shots" {
  export STUB_COUNT=3
  shoot "$OUT" --url "$URL" --presets desktop --selector .card
  assert_success
  assert_output --partial '"matched":3'
  [ -f "$OUT/desktop-00-element.png" ]
  [ -f "$OUT/desktop-01-context.png" ]
}

@test "missing selector gives exit 1" {
  export STUB_COUNT=0
  shoot "$OUT" --url "$URL" --presets desktop --selector .gone
  assert_failure 1
  assert_output --partial '"ok":false'
  assert_output --partial "selector matched nothing"
}

@test "-reduced passes reducedMotion reduce" {
  shoot "$OUT" --url "$URL" --presets desktop-reduced
  assert_success
  run head -n 2 "$STUB_LOG"
  assert_output --partial '"reducedMotion":"reduce"'
}

@test "without -reduced, reducedMotion is no-preference" {
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  run head -n 2 "$STUB_LOG"
  assert_output --partial '"reducedMotion":"no-preference"'
}

@test "firefox context has no isMobile; chromium does" {
  shoot "$OUT" --url "$URL" --presets phone --browser firefox
  assert_success
  run cat "$STUB_LOG"
  assert_output --partial "launch firefox"
  refute_output --partial "isMobile"
  rm "$STUB_LOG"
  shoot "$BATS_TEST_TMPDIR/out2" --url "$URL" --presets phone
  run cat "$STUB_LOG"
  assert_output --partial '"isMobile":true'
}

@test "a very tall page is capped at 60 shots, reports truncated and fails" {
  export STUB_HEIGHT=200000
  shoot "$OUT" --url "$URL" --presets desktop
  assert_failure 1
  assert_output --partial '"ok":false'
  assert_output --partial '"failure":"truncated:'
  assert_output --partial '"truncated":true'
  [ -f "$OUT/desktop-60.png" ]
  [ ! -e "$OUT/desktop-61.png" ]
}

@test "a short page ends at the exact bottom and is not truncated" {
  export STUB_HEIGHT=2000
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"truncated":false'
  [ -f "$OUT/desktop-03.png" ]
  [ ! -e "$OUT/desktop-04.png" ]
}

@test "a widened phone layout is reshot without mobile emulation" {
  export STUB_WIDE=1
  shoot "$OUT" --url "$URL" --presets phone
  assert_success
  assert_output --partial '"sidewaysPx":390'
  assert_output --partial '"screens":1.1'
  assert_output --partial '"mobileEmulationOff":true'
  assert_output --partial '"abortedRequests":2'
  assert_output --partial '"shots":["phone-01.png","phone-02.png"]'
  [ -f "$OUT/sheet-phone.png" ]
}

@test "without a viewport meta the mobile layout is kept, overflow still reported" {
  export STUB_WIDE=1 STUB_META=""
  shoot "$OUT" --url "$URL" --presets phone
  assert_success
  assert_output --partial '"sidewaysPx":390'
  refute_output --partial "mobileEmulationOff"
  assert_output --partial '"shots":["phone-01.png"]'
}

@test "a page that will not scroll saves one shot, reports truncated and fails" {
  export STUB_STUCK=1 STUB_HEIGHT=3000
  shoot "$OUT" --url "$URL" --presets desktop
  assert_failure 1
  assert_output --partial '"shots":["desktop-01.png"]'
  assert_output --partial '"truncated":true'
}

@test "a full-screen inner scroll container is stepped through" {
  export STUB_INNER=big
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"scrolled":"inner"'
  assert_output --partial '"screens":5.6'
  [ -f "$OUT/desktop-07.png" ]
  [ ! -e "$OUT/desktop-08.png" ]
}

@test "a small scroll box does not take over from the document" {
  export STUB_INNER=small
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"shots":["desktop-01.png"]'
  assert_output --partial '"screens":1,'
  refute_output --partial '"scrolled"'
}

@test "a fixed-width viewport meta is not retaken" {
  export STUB_WIDE=1 STUB_META="width=1024, initial-scale=1"
  shoot "$OUT" --url "$URL" --presets phone
  assert_success
  refute_output --partial "mobileEmulationOff"
}

@test "initial-scale=1 with no width is retaken" {
  export STUB_WIDE=1 STUB_META="initial-scale=1.0"
  shoot "$OUT" --url "$URL" --presets phone
  assert_success
  assert_output --partial '"mobileEmulationOff":true'
}

@test "a late retake deletes only its own preset's pictures" {
  export STUB_LATE=1
  shoot "$OUT" --url "$URL" --presets desktop,phone
  assert_success
  assert_output --partial '"shots":["phone-01.png","phone-02.png"]'
  [ -f "$OUT/desktop-01.png" ]
  [ -f "$OUT/sheet-desktop.png" ]
  [ -f "$OUT/phone-02.png" ]
  [ ! -e "$OUT/phone-03.png" ]
}

@test "--wait with a missing selector gives exit 1" {
  export STUB_NO_WAIT=1
  shoot "$OUT" --url "$URL" --presets desktop --wait .never
  assert_failure 1
  assert_output --partial '"ok":false'
  assert_output --partial "waitForSelector"
}

@test "a document overflowing by a few pixels still steps the inner box" {
  export STUB_INNER=big STUB_HEIGHT=916
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"scrolled":"inner"'
  [ -f "$OUT/desktop-07.png" ]
  refute_output --partial '"unseen"'
}

@test "both scrolling far, inner further: document is reported unseen" {
  export STUB_INNER=big STUB_HEIGHT=3000
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"ok":true'
  assert_output --partial '"scrolled":"inner"'
  assert_output --partial '"unseen":"document"'
}

@test "both scrolling far, document further: inner box is reported unseen" {
  export STUB_INNER=big STUB_HEIGHT=10000
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"unseen":"inner"'
  refute_output --partial '"scrolled"'
}

@test "a long page with a small scroll box is stepped as before" {
  export STUB_INNER=small STUB_HEIGHT=3000
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"shots":["desktop-01.png","desktop-02.png","desktop-03.png","desktop-04.png"]'
  refute_output --partial '"scrolled"'
  refute_output --partial '"unseen"'
}

@test "an inner panel taller than the screen fails the preset" {
  export STUB_INNER=tall
  shoot "$OUT" --url "$URL" --presets desktop
  assert_failure 1
  assert_output --partial '"ok":false'
  assert_output --partial "does not fit the screen; its content cannot be photographed completely"
}

@test "an inner panel hanging off the side fails the preset" {
  export STUB_INNER=offside
  shoot "$OUT" --url "$URL" --presets desktop
  assert_failure 1
  assert_output --partial "does not fit the screen"
}

@test "a 100vh panel pushed down by a body margin still passes" {
  export STUB_INNER=big STUB_HEIGHT=916 STUB_TOP=8
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"scrolled":"inner"'
  [ -f "$OUT/desktop-07.png" ]
}

@test "launch args reach launch() in order, keeping an = inside a switch" {
  shoot "$OUT" --url "$URL" --presets desktop --launch-args=--use-angle=metal,--enable-gpu,--ignore-gpu-blocklist
  assert_success
  run grep '^args ' "$STUB_LOG"
  assert_output 'args [{"args":["--use-angle=metal","--enable-gpu","--ignore-gpu-blocklist"]}]'
}

@test "without --launch-args, launch() gets no arguments" {
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  run cat "$STUB_LOG"
  assert_line "launch chromium"
  refute_line --regexp '^args '
}

@test "usage: --launch-args in the space form names the = form" {
  shoot "$OUT" --url "$URL" --launch-args --enable-gpu
  assert_usage_error
  assert_output --partial "--launch-args=<list>"
}

@test "usage: only --launch-args takes the = form" {
  shoot "$OUT" --url="$URL"
  assert_usage_error
  assert_output --partial "unknown option"
}

# Each list is refused, and the message names the item and the allowed switches.
assert_refused_switch() {
  shoot "$OUT" --url "$URL" "--launch-args=$1"
  assert_usage_error
  assert_output --partial "\"$2\" is not allowed; allowed switches: --use-angle,"
}

@test "usage: empty launch arg" {
  assert_refused_switch "" ""
  assert_refused_switch "--enable-gpu," ""
  assert_refused_switch "--enable-gpu,,--use-gl=angle" ""
}

@test "usage: a switch outside the allowlist, or in another case" {
  for item in --proxy-pac-url=x --no-sandbox --USE-ANGLE=metal enable-gpu; do
    assert_refused_switch "--enable-gpu,$item" "$item"
  done
}

@test "usage: an allowed switch with a bad value" {
  for item in "--use-angle=a b" --use-angle= --use-angle=a=b --use-gl=/x; do
    assert_refused_switch "$item" "$item"
  done
}

@test "usage: --launch-args only with chromium" {
  for name in firefox webkit; do
    shoot "$OUT" --url "$URL" --browser "$name" --launch-args=--enable-gpu
    assert_usage_error
    assert_output --partial "only with --browser chromium"
  done
}

@test "the unmasked WebGL renderer is reported and the context released" {
  export STUB_RENDERER="Stub GPU"
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"renderer":"Stub GPU"'
  run grep -c '^context lost$' "$STUB_LOG"
  assert_output "1"
}

@test "without the debug extension the plain RENDERER is reported" {
  export STUB_RENDERER="Stub GPU" STUB_MASKED=1
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"renderer":"masked renderer"'
}

@test "no WebGL gives renderer null and ok stays true" {
  export STUB_RENDERER=none
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"ok":true'
  assert_output --partial '"renderer":null'
}

@test "a throwing canvas gives renderer null and ok stays true" {
  export STUB_RENDERER=throw
  shoot "$OUT" --url "$URL" --presets desktop
  assert_success
  assert_output --partial '"ok":true'
  assert_output --partial '"renderer":null'
  refute_output --partial '"failure"'
}
