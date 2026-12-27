#!/usr/bin/env node
// Screenshot a page at several screen sizes, for page-redesign work.
//
// Usage:
//   node shoot.mjs <outDir> --url <url> [options]
//
//   --url <url>           http, https or file URL (required)
//   --presets <list>      comma list of desktop, laptop, wide, tablet, phone, small;
//                         add "-reduced" for reduced motion
//                         (default desktop,laptop,phone,small)
//   --selector <css>      shoot one element (and its context) instead of the page
//   --wait <css>          wait up to 30 s for this selector before shooting
//   --settle <ms>         extra wait before shooting (default 1500)
//   --browser <name>      chromium (default), firefox or webkit
//   --playwright <dir>    project whose installed Playwright to use (default: cwd)
//   --launch-args=<list>  comma list of chromium graphics switches (see
//                         GRAPHICS_SWITCHES); the "=" form is required
//
// Example (GPU rendering on macOS):
//   node shoot.mjs out --url <url> --launch-args=--use-angle=metal,--enable-gpu
//
// Only GET and HEAD requests are let through, so a run cannot submit a form.
// A page's GET side effects still happen, and WebSockets are not routed.
// Phone presets emulate a mobile browser, so a missing viewport meta tag shows.
// If content overflowing sideways widens that layout, the preset is shot again
// without mobile emulation and reports mobileEmulationOff: true.
// A widened page is loaded a second time, so its GET requests repeat.
// Firefox has no mobile emulation, so there is no retake there.
// Either the document or a scroll container covering half the screen is stepped
// through, whichever scrolls further; the container reports scrolled: "inner".
// If the other one also scrolls more than 10% of the screen height, its content
// is not all shot: unseen: "document" or "inner" (ok is not affected).
// Limit: the document, or ONE inner panel that fits on the screen (else the preset
// fails). Not found, so not reported: panels in iframes or shadow DOM, and a
// second panel beside the chosen one. Not checked: a panel clipped by its parent,
// covered by a fixed bar, or changing size while it is stepped through.
// "renderer" is the WebGL renderer the browser used (null: none, or not read). A
// software one such as SwiftShader may make a WebGL page show a simpler version.
// Prints one JSON line per preset. Exit 0 all ok, 1 a preset failed, 2 bad usage.

import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join, resolve } from 'node:path';

const PRESETS = {
  desktop: { width: 1440, height: 900, scale: 2 },
  laptop: { width: 1280, height: 720, scale: 2 },
  wide: { width: 1920, height: 1080, scale: 1 },
  tablet: { width: 820, height: 1180, scale: 2, touch: true },
  phone: { width: 390, height: 844, scale: 3, touch: true, mobile: true },
  small: { width: 360, height: 640, scale: 2, touch: true, mobile: true },
};
const BROWSERS = ['chromium', 'firefox', 'webkit'];
const OPTIONS = ['url', 'presets', 'selector', 'wait', 'settle', 'browser', 'playwright', 'launch-args'];
// Graphics only: anything else could undo the GET-only rule or the run's own profile.
const GRAPHICS_SWITCHES = ['--use-angle', '--use-gl', '--enable-gpu', '--disable-gpu', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'];
const MAX_SHOTS = 60;

function die(message) {
  console.error(`shoot: ${message}`);
  process.exit(2);
}

// Parse and check everything before a browser starts or outDir is created.
function parseArgs(argv) {
  const opts = { presets: 'desktop,laptop,phone,small', settle: '1500', browser: 'chromium' };
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    if (!argv[i].startsWith('--')) {
      positional.push(argv[i]);
      continue;
    }
    // Its values start with "--", so only this option takes the "=" form.
    if (argv[i].startsWith('--launch-args=')) {
      opts['launch-args'] = argv[i].slice('--launch-args='.length);
      continue;
    }
    const name = argv[i].slice(2);
    if (!OPTIONS.includes(name)) die(`unknown option ${argv[i]}`);
    const value = argv[++i];
    if (!value || value.startsWith('--')) {
      die(`--${name} needs a value${name === 'launch-args' ? '; write it as --launch-args=<list>' : ''}`);
    }
    opts[name] = value;
  }
  if (positional.length !== 1) die('usage: node shoot.mjs <outDir> --url <url> [options]');
  if (!opts.url) die('--url is required');
  const protocol = URL.canParse(opts.url) ? new URL(opts.url).protocol : '';
  if (!['http:', 'https:', 'file:'].includes(protocol)) die('--url must be http, https or file');
  if (!BROWSERS.includes(opts.browser)) die(`unknown browser ${opts.browser}`);
  if (!/^\d+$/.test(opts.settle)) die('--settle must be a non-negative integer');
  opts.settle = Number(opts.settle);
  if (opts['launch-args'] !== undefined) {
    if (opts.browser !== 'chromium') die('--launch-args works only with --browser chromium');
    opts.launchArgs = opts['launch-args'].split(',');
    for (const item of opts.launchArgs) {
      const [name, ...rest] = item.split('=');
      const badValue = rest.length && !/^[a-z0-9_-]+$/i.test(rest.join('='));
      if (!GRAPHICS_SWITCHES.includes(name) || badValue) {
        die(`--launch-args: "${item}" is not allowed; allowed switches: ${GRAPHICS_SWITCHES.join(', ')}`);
      }
    }
  }
  opts.presets = [...new Set(opts.presets.split(','))];
  for (const preset of opts.presets) {
    if (!Object.hasOwn(PRESETS, preset.replace(/-reduced$/, ''))) die(`unknown preset ${preset}`);
  }
  opts.outDir = resolve(positional[0]);
  // Earlier "before" pictures must never be overwritten.
  if (existsSync(opts.outDir)) {
    let entries;
    try {
      entries = readdirSync(opts.outDir);
    } catch {
      die(`${opts.outDir} is not a readable directory`);
    }
    if (entries.length) die(`${opts.outDir} is not empty; choose a new directory`);
  }
  return opts;
}

function loadPlaywright(dir) {
  const require = createRequire(join(resolve(dir), 'noop.js'));
  for (const name of ['@playwright/test', 'playwright']) {
    try {
      require.resolve(name);
    } catch {
      continue;
    }
    return require(name);
  }
  die(`no Playwright found from ${resolve(dir)}; pass --playwright <dir> of a project that has it installed`);
}

const sizeOf = (preset) => PRESETS[preset.replace(/-reduced$/, '')];

function contextOptions(preset, browserName, mobileOff) {
  const p = sizeOf(preset);
  const options = {
    viewport: { width: p.width, height: p.height },
    deviceScaleFactor: p.scale,
    hasTouch: Boolean(p.touch),
    reducedMotion: preset.endsWith('-reduced') ? 'reduce' : 'no-preference',
    serviceWorkers: 'block', // worker requests can bypass page routing
  };
  if (browserName !== 'firefox') options.isMobile = Boolean(p.mobile) && !mobileOff;
  return options;
}

// Has overflow stretched a mobile layout past the device width? Without a
// device-width viewport meta the wide layout is what a phone really shows.
async function widened(page, width) {
  return page.evaluate((deviceWidth) => {
    const meta = document.querySelector('meta[name="viewport"]')?.content ?? '';
    const set = Object.fromEntries(meta.toLowerCase().split(/[,;]/).map((pair) => pair.split('=').map((s) => s.trim())));
    // A fixed width (width=1024) is the page's own choice, not overflow.
    const fitsDevice = set.width === undefined ? Number(set['initial-scale']) === 1 : set.width === 'device-width';
    return window.innerWidth > deviceWidth && fitsDevice;
  }, width);
}

// App-style layouts scroll a container instead of (or as well as) the document.
// Find the largest one filling at least half the screen, and step whichever of
// the two scrolls further.
async function chooseScroller(page) {
  return page.evaluate(() => {
    let box = null;
    let largest = (window.innerWidth * window.innerHeight) / 2;
    for (const el of document.querySelectorAll('*')) {
      if (el === document.documentElement || el.scrollHeight <= el.clientHeight) continue;
      const style = getComputedStyle(el);
      if (!['auto', 'scroll'].includes(style.overflowY) || style.visibility === 'hidden') continue;
      const rect = el.getBoundingClientRect();
      const wide = Math.min(rect.right, window.innerWidth) - Math.max(rect.left, 0);
      const tall = Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, 0);
      const area = Math.max(0, wide) * Math.max(0, tall);
      if (area < largest) continue;
      largest = area;
      box = el;
    }
    const documentRange = document.documentElement.scrollHeight - window.innerHeight;
    const innerRange = box ? box.scrollHeight - box.clientHeight : 0;
    const inner = innerRange > Math.max(0, documentRange);
    window.shootScroller = inner ? box : null;
    // A container pushed partly off screen (body margin) is brought into view.
    let fits = true;
    if (inner) {
      box.scrollIntoView({ block: 'nearest', behavior: 'instant' });
      // Whatever hangs off the screen stays out of view at every scroll step.
      const { top, bottom, left, right } = box.getBoundingClientRect();
      fits = top >= -2 && left >= -2 && bottom <= window.innerHeight + 2 && right <= window.innerWidth + 2;
    }
    const other = inner ? documentRange : innerRange;
    const unseen = other > window.innerHeight * 0.1 ? (inner ? 'document' : 'inner') : null;
    return { inner, unseen, fits };
  });
}

async function shootPage(page, preset, outDir, result) {
  let y = 0;
  let shotAt = null;
  const { inner, unseen, fits } = await chooseScroller(page);
  if (inner) result.scrolled = 'inner';
  if (unseen) result.unseen = unseen;
  if (!fits) {
    throw new Error('the page scrolls inside a panel that does not fit the screen; its content cannot be photographed completely');
  }
  for (;;) {
    await page.evaluate((top) => (window.shootScroller ?? window).scrollTo({ top, behavior: 'instant' }), y);
    await page.waitForTimeout(400);
    // Re-read each time: lazy content can make the page grow.
    const { at, view, bottom } = await page.evaluate(() => {
      const box = window.shootScroller;
      if (box && !box.isConnected) throw new Error('the inner scroll container was replaced while shooting');
      const view = box ? box.clientHeight : window.innerHeight;
      return {
        at: Math.round(box ? box.scrollTop : window.scrollY),
        view,
        bottom: (box ?? document.documentElement).scrollHeight - view,
      };
    });
    if (at !== shotAt) {
      const name = `${preset}-${String(result.shots.length + 1).padStart(2, '0')}.png`;
      await page.screenshot({ path: join(outDir, name) });
      result.shots.push(name);
      shotAt = at;
    }
    if (y >= bottom) {
      if (shotAt < bottom - 2) result.truncated = true; // the page would not scroll
      return;
    }
    if (result.shots.length >= MAX_SHOTS) {
      result.truncated = true;
      return;
    }
    y = Math.min(y + Math.floor(view * 0.85), bottom);
  }
}

async function shootElement(page, selector, preset, outDir, result) {
  const found = page.locator(selector);
  result.matched = await found.count();
  if (!result.matched) throw new Error(`selector matched nothing: ${selector}`);
  const element = found.first();
  await element.scrollIntoViewIfNeeded();
  await page.waitForTimeout(400);
  const [alone, context] = [`${preset}-00-element.png`, `${preset}-01-context.png`];
  await element.screenshot({ path: join(outDir, alone) });
  result.shots.push(alone);
  await page.screenshot({ path: join(outDir, context) });
  result.shots.push(context);
}

async function contactSheet(browser, preset, outDir, shots) {
  const figures = shots.map((name) => {
    const data = readFileSync(join(outDir, name)).toString('base64');
    return `<figure><img src="data:image/png;base64,${data}"><figcaption>${name}</figcaption></figure>`;
  });
  const context = await browser.newContext({ viewport: { width: 1800, height: 900 } });
  try {
    const page = await context.newPage();
    await page.setContent(`<style>
      body{margin:0;padding:12px;background:#777;font:14px sans-serif;
           display:grid;grid-template-columns:repeat(5,1fr);gap:12px;align-items:start}
      figure{margin:0;background:#fff}img{display:block;width:100%}figcaption{padding:4px}
    </style>${figures.join('')}`);
    await page.screenshot({ path: join(outDir, `sheet-${preset}.png`), fullPage: true });
  } finally {
    await context.close();
  }
}

// The WebGL renderer, read from a throwaway canvas. Any error gives null.
async function webglRenderer(page) {
  try {
    return await page.evaluate(() => {
      const gl = document.createElement('canvas').getContext('webgl');
      if (!gl) return null;
      const debug = gl.getExtension('WEBGL_debug_renderer_info');
      const name = gl.getParameter(debug ? debug.UNMASKED_RENDERER_WEBGL : gl.RENDERER);
      gl.getExtension('WEBGL_lose_context')?.loseContext();
      return typeof name === 'string' ? name : null;
    });
  } catch {
    return null;
  }
}

// One pass over a preset. Returns null if it must be redone without mobile emulation.
async function attempt(browser, preset, opts, mobileOff) {
  const result = { preset, ok: false, status: null, shots: [], screens: null, sidewaysPx: null, abortedRequests: 0, truncated: false, renderer: null };
  if (opts.selector) result.matched = 0;
  if (mobileOff) result.mobileEmulationOff = true;
  const errors = new Set();
  const note = (text) => errors.size < 20 && errors.add(String(text).slice(0, 200));
  let context;
  try {
    const options = contextOptions(preset, opts.browser, mobileOff);
    const size = sizeOf(preset);
    context = await browser.newContext(options);
    // Routed on the context, so popups are covered too.
    await context.route('**/*', (route) => {
      if (['GET', 'HEAD'].includes(route.request().method())) return route.continue();
      result.abortedRequests++;
      return route.abort();
    });
    const page = await context.newPage();
    page.on('console', (message) => message.type() === 'error' && note(message.text()));
    page.on('pageerror', (error) => note(error.message));
    const response = await page.goto(opts.url, { waitUntil: 'load' });
    result.status = response?.status() ?? null; // file URLs may have no response
    if (result.status >= 400) throw new Error(`HTTP ${result.status}`);
    if (opts.wait) await page.waitForSelector(opts.wait, { timeout: 30000 });
    await page.waitForTimeout(opts.settle);
    const retake = async () => options.isMobile && (await widened(page, size.width));
    if (await retake()) return null;
    if (opts.selector) await shootElement(page, opts.selector, preset, opts.outDir, result);
    else await shootPage(page, preset, opts.outDir, result);
    // Checked again: content loaded while scrolling can widen the layout too.
    if (await retake()) {
      for (const name of result.shots) rmSync(join(opts.outDir, name)); // written just now
      return null;
    }
    const extent = await page.evaluate(() => {
      const box = window.shootScroller;
      const hidden = box ? box.scrollHeight - box.clientHeight : 0;
      return { height: document.documentElement.scrollHeight + hidden, width: document.documentElement.scrollWidth };
    });
    result.screens = Math.round((extent.height / size.height) * 10) / 10;
    result.sidewaysPx = Math.max(0, extent.width - size.width);
    result.renderer = await webglRenderer(page);
    await contactSheet(browser, preset, opts.outDir, result.shots);
    if (result.truncated) result.failure = 'truncated: the shots do not reach the bottom of the page';
    result.ok = !result.truncated;
  } catch (error) {
    result.failure = String(error.message).split('\n')[0];
  } finally {
    await context?.close();
  }
  result.errors = [...errors];
  return result;
}

const opts = parseArgs(process.argv.slice(2));
const playwright = loadPlaywright(opts.playwright ?? process.cwd());
mkdirSync(opts.outDir, { recursive: true });
const browser = await playwright[opts.browser].launch(...(opts.launchArgs ? [{ args: opts.launchArgs }] : []));
try {
  for (const preset of opts.presets) {
    const result = (await attempt(browser, preset, opts, false)) ?? (await attempt(browser, preset, opts, true));
    if (!result.ok) process.exitCode = 1;
    console.log(JSON.stringify(result));
  }
} finally {
  await browser.close();
}
