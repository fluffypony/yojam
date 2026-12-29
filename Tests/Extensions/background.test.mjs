import assert from "node:assert/strict";
import { afterEach, beforeEach, test } from "node:test";

const event = () => ({ listeners: [], addListener(listener) { this.listeners.push(listener); } });
let resolveSettings;
let navigations; // what a tab or the native host opens
let currentTab; // the tab whose event the extension handles
let returned; // links that the extension reports as possibly opened by Yojam
let sequence = 0;

const FIREFOX = { getBrowserInfo: async () => ({ name: "Firefox" }) };
const ORION = {};

beforeEach(() => {
  navigations = [];
  returned = [];
  globalThis.browser = { runtime: FIREFOX, contextualIdentities: { query: async () => [] } };
  const settings = new Promise(resolve => { resolveSettings = resolve; });
  globalThis.chrome = {
    runtime: { getURL: path => `moz-extension://test/${path}`,
      onStartup: event(), onInstalled: event(), onMessage: event(),
      sendNativeMessage: async (_host, { action, url }) => {
        if (action === "returned") returned.push(url);
        else navigations.push({ id: currentTab, action, url: `yojam://route?${new URLSearchParams({ url })}` });
        return { ok: true };
      } },
    storage: { local: { get: () => settings }, onChanged: event() },
    webNavigation: { onBeforeNavigate: event(), onCommitted: event(), onCompleted: event(),
      onErrorOccurred: event() },
    contextMenus: { onClicked: event(), removeAll: async () => {}, create() {} },
    commands: { onCommand: event() },
    tabs: {
      update: async (id, properties) => navigations.push({ id, ...properties }),
      query: async () => [],
    },
  };
});

afterEach(() => { delete globalThis.chrome; delete globalThis.browser; });

async function loadWorker() {
  const url = new URL("../../Extensions/shared/background.js", import.meta.url);
  await import(`${url}?test=${++sequence}`);
  return chrome.webNavigation?.onBeforeNavigate.listeners[0];
}

test("Firefox navigation waits for its saved Always Route setting", async () => {
  const navigate = await loadWorker();
  let finished = false;
  const pending = navigate({ frameId: 0, tabId: 5, url: "https://example.com/work" })
    .then(() => { finished = true; });
  await Promise.resolve();
  assert.equal(finished, false);
  resolveSettings({ alwaysRoute: true });
  await pending;
  assert.equal(navigations.length, 1);
  assert.equal(new URL(navigations[0].url).searchParams.get("url"), "https://example.com/work");
});

test("a saved disabled setting leaves the navigation alone", async () => {
  const navigate = await loadWorker();
  const pending = navigate({ frameId: 0, tabId: 5, url: "https://example.com/" });
  resolveSettings({ alwaysRoute: false });
  await pending;
  assert.deepEqual(navigations, []);
});

test("settings changes update routing without a separate runtime message", async () => {
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: false });
  await navigate({ frameId: 0, tabId: 5, url: "https://example.com/" });
  chrome.storage.onChanged.listeners[0]({ alwaysRoute: { newValue: true } }, "local");
  await navigate({ frameId: 0, tabId: 6, url: "https://example.com/" });
  assert.equal(navigations.length, 1);
  chrome.storage.onChanged.listeners[0]({ alwaysRoute: { newValue: false } }, "local");
  await navigate({ frameId: 0, tabId: 7, url: "https://example.com/" });
  assert.equal(navigations.length, 1);
});

test("routing failure reaches the popup as a failure", async () => {
  await loadWorker();
  resolveSettings({ alwaysRoute: false });
  chrome.runtime.sendNativeMessage = async () => ({ ok: false, error: "Invalid URL" });
  const response = await new Promise(resolve => {
    const asyncResponse = chrome.runtime.onMessage.listeners[0](
      { action: "route", url: "https://example.com/" }, {}, resolve);
    assert.equal(asyncResponse, true);
  });
  assert.deepEqual(response, { ok: false, error: "Invalid URL" });
});

test("the worker owns native preview and derives its source", async () => {
  chrome.runtime.getURL = path => `chrome-extension://test/${path}`;
  delete globalThis.browser;
  delete chrome.webNavigation;
  delete chrome.storage;
  await loadWorker();
  const preview = { summary: "Would show picker (preselected: Safari)" };
  chrome.runtime.sendNativeMessage = async (host, request) => {
    assert.equal(host, "org.yojam.host");
    assert.deepEqual(request, {
      action: "preview", url: "https://example.com/", source: "com.yojam.source.chrome-extension",
    });
    return { ok: true, preview };
  };
  const response = await new Promise(resolve => {
    assert.equal(chrome.runtime.onMessage.listeners[0](
      { action: "preview", url: "https://example.com/", source: "caller-supplied-source" }, {}, resolve), true);
  });
  assert.deepEqual(response, { ok: true, preview });
});

test("a rejected native preview reaches the popup without claiming success", async () => {
  await loadWorker();
  resolveSettings({ alwaysRoute: false });
  chrome.runtime.sendNativeMessage = async () => ({ ok: false, error: "Cannot load config" });
  const response = await new Promise(resolve => {
    chrome.runtime.onMessage.listeners[0](
      { action: "preview", url: "https://example.com/" }, {}, resolve);
  });
  assert.deepEqual(response, { ok: false, preview: null });
});

test("the Safari worker supplies the Safari source for native preview", async () => {
  chrome.runtime.getURL = path => `safari-web-extension://test/${path}`;
  delete globalThis.browser;
  await loadWorker();
  chrome.runtime.sendNativeMessage = async (_host, request) => {
    assert.equal(request.source, "com.yojam.source.safari-extension");
    return { ok: true, preview: { summary: "Would show picker" } };
  };
  const response = await new Promise(resolve => {
    chrome.runtime.onMessage.listeners[0](
      { action: "preview", url: "https://example.com/" }, {}, resolve);
  });
  assert.equal(response.ok, true);
});

test("Chromium ignores saved automatic routing and registers no navigation listener", async () => {
  chrome.runtime.getURL = path => `chrome-extension://test/${path}`;
  delete globalThis.browser;
  chrome.storage.local.get = () => { throw new Error("Chrome must not read automatic routing settings"); };
  await loadWorker();
  assert.equal(chrome.webNavigation.onBeforeNavigate.listeners.length, 0);
  assert.equal(chrome.webNavigation.onCommitted.listeners.length, 0);
  assert.equal(chrome.webNavigation.onErrorOccurred.listeners.length, 0);
  assert.equal(chrome.storage.onChanged.listeners.length, 0);
});

test("Chromium explicit routing works without navigation or storage permissions", async () => {
  chrome.runtime.getURL = path => `chrome-extension://test/${path}`;
  delete globalThis.browser;
  delete chrome.webNavigation;
  delete chrome.storage;
  await loadWorker();
  const response = await new Promise(resolve => {
    chrome.runtime.onMessage.listeners[0](
      { action: "route", url: "https://example.com/" }, {}, resolve);
  });
  assert.deepEqual(response, { ok: true, transport: "native" });
});

test("container APIs keep Orion interception without Firefox manifest metadata", async () => {
  browser.runtime = ORION;
  chrome.runtime.getURL = path => `chrome-extension://test/${path}`;
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: false });
  await navigate({ frameId: 0, tabId: 5,
    url: "https://yojam-container.invalid/open?c=Missing&u=https%3A%2F%2Fexample.com" });
  assert.deepEqual(navigations, [{ id: 5, url: "chrome-extension://test/container-error.html" }]);
});

const route = (navigate, tabId, url = "https://example.com/work") => {
  currentTab = tabId;
  return navigate({ frameId: 0, tabId, url });
};
// Like the browser, it hands out copies.
const storageArea = (data = {}) => ({
  data,
  get: async keys => structuredClone(
    Object.fromEntries(keys.filter(key => key in data).map(key => [key, data[key]]))),
  set: async values => { Object.assign(data, structuredClone(values)); },
});

test("a link Yojam hands back loads in its new tab, once", async () => {
  // The user can have opened that tab, so in Firefox the extension asks Yojam.
  for (const [runtime, reported] of [[FIREFOX, 1], [ORION, 0]]) {
    browser.runtime = runtime;
    navigations = [];
    returned = [];
    chrome.webNavigation.onBeforeNavigate = event();
    const navigate = await loadWorker();
    resolveSettings({ alwaysRoute: true });
    await route(navigate, 1);
    await route(navigate, 2);
    assert.equal(navigations.length, 1);
    assert.equal(returned.length, reported);
    await route(navigate, 3);
    assert.equal(navigations.length, 2);
    assert.equal(returned.length, reported);
  }
});

test("without the native host a link Yojam hands back still loads", async () => {
  chrome.runtime.sendNativeMessage = async () => { throw new Error("no such host"); };
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  await route(navigate, 2);
  assert.equal(navigations.length, 1);
});

/** Sends events: [seconds, tab, "before" | "committed" | "completed" | "error", url]. */
async function play(t, events, restart = async () => {}) {
  let now = 0;
  t.mock.method(Date, "now", () => 1_000_000 + now * 1000);
  await loadWorker();
  resolveSettings({ alwaysRoute: true });
  const names = { before: "onBeforeNavigate", committed: "onCommitted", completed: "onCompleted",
    error: "onErrorOccurred" };
  for (const [seconds, tabId, name, url] of events) {
    if (name === "restart") { await restart(); continue; }
    now = seconds;
    currentTab = tabId;
    for (const listener of chrome.webNavigation[names[name]].listeners) {
      await listener({ frameId: 0, tabId, url });
    }
  }
  return navigations.map(({ id, url }) => [id, new URL(url).searchParams.get("url")]);
}

// Recorded in Firefox 156. The link is clicked in tab 1, and Yojam opens it in tab 2.
const page = "https://example.com/work";
const recordings = {
  "a slow page that moves the tab to another process": [
    [0, 1, "before", page], [0.4, 2, "committed", "about:blank"], [0.4, 2, "before", page],
    [4, 1, "before", page], [4, 1, "committed", page],
    [4.4, 2, "committed", "about:blank"], [4.4, 2, "before", page], [4.4, 2, "committed", page],
  ],
  "a redirect to another process": [
    [0, 1, "before", "http://slack.com/"], [0.5, 2, "before", "http://slack.com/"],
    [4, 1, "before", "https://slack.com/"], [4, 1, "committed", "https://slack.com/"],
    [5, 2, "committed", "about:blank"], [5, 2, "before", "https://slack.com/"],
    [5, 2, "committed", "https://slack.com/"],
  ],
  "a site without HTTPS whose page leads on to another": [
    [0, 1, "before", "http://neverssl.com/"], [0.5, 2, "before", "http://neverssl.com/"],
    [4, 2, "error", "http://neverssl.com/"], [4, 2, "committed", "about:blank"],
    [4, 2, "before", "https://neverssl.com/"], [4, 2, "committed", "https://neverssl.com/"],
    [4, 2, "error", "https://neverssl.com/"], [4, 2, "before", "http://a.neverssl.com/online"],
    [7.5, 2, "error", "http://a.neverssl.com/online"], [7.5, 2, "before", "http://a.neverssl.com/online"],
    [8.5, 2, "before", "http://a.neverssl.com/online/"], [8.5, 2, "committed", "http://a.neverssl.com/online/"],
  ],
  "a page that leads on after a slow change to HTTPS": [
    [0, 1, "before", "http://youtu.be/a"], [0.1, 1, "error", "http://youtu.be/a"],
    [0.1, 1, "before", "https://youtu.be/a"], [2, 1, "before", "https://www.youtube.com/a"],
    [2, 1, "committed", "https://www.youtube.com/a"],
    [3.7, 1, "error", "https://www.youtube.com/a"], [3.7, 1, "before", "https://www.youtube.com/a?theme"],
  ],
  "a host that does not exist": [
    [0, 1, "before", "http://nope.invalid/"], [0.5, 2, "before", "http://nope.invalid/"],
    [5, 1, "error", "http://nope.invalid/"], [5, 1, "before", "http://nope.invalid/"],
    [5, 1, "committed", "http://nope.invalid/"], [5, 2, "error", "http://nope.invalid/"],
    [5, 2, "committed", "about:blank"], [5, 2, "before", "http://nope.invalid/"],
    [5, 2, "committed", "http://nope.invalid/"],
  ],
};
for (const [name, events] of Object.entries(recordings)) {
  test(`Yojam gets a link once: ${name}`, async t => {
    const link = events[0][3];
    assert.deepEqual(await play(t, events), [[1, link]]);
    assert.deepEqual(returned, events.some(([, tab]) => tab === 2) ? [link] : []);
  });
}

test("a suspended event page still knows what the tabs load", async t => {
  chrome.storage.session = storageArea();
  const [clicked, blank, back, ...rest] = recordings["a slow page that moves the tab to another process"];
  const late = rest.map(([seconds, ...event]) => [seconds + 40, ...event]);
  const restart = async () => {
    for (const name of Object.keys(chrome.webNavigation)) chrome.webNavigation[name] = event();
    await loadWorker();
  };
  const pause = [0, 0, "restart"];
  assert.deepEqual(
    await play(t, [clicked, pause, blank, back, pause, ...late], restart), [[1, page]]);
  assert.deepEqual(returned, [page]);
});

for (const end of ["committed", "completed", "error"]) {
  test(`the same link in the original tab is routed again after ${end}`, async t => {
    const again = [[0, 1, "before", page], [0.5, 1, end, page], [4, 1, "before", page]];
    assert.deepEqual(await play(t, again), [[1, page], [1, page]]);
  });
}

test("a click ends the slow load before it and is routed", async t => {
  const other = "https://example.com/other";
  assert.deepEqual(await play(t, [
    [0, 1, "before", page], [5, 1, "error", page], [5, 1, "before", other],
  ]), [[1, page], [1, other]]);
});

test("a link that Yojam opened can redirect to another site after a while", async t => {
  const other = "https://example.org/";
  assert.deepEqual(await play(t, [
    [0, 1, "before", page], [0.5, 2, "before", page], [0.6, 1, "committed", page],
    [6, 2, "error", page], [6, 2, "before", other], [6, 2, "committed", other],
  ]), [[1, page]]);
});

test("a link after one that Yojam opened and that brought no page is routed", async t => {
  const other = "https://example.com/other";
  assert.deepEqual(await play(t, [
    [0, 1, "before", page], [0.5, 2, "before", page], [7, 2, "error", page], [15, 2, "before", other],
  ]), [[1, page], [2, other]]);
});

test("a stopped link does not lengthen the pause of the next page", async t => {
  const [bookmark, clicked] = ["b", "c"].map(name => `https://example.org/${name}`);
  assert.deepEqual(await play(t, [
    [0, 1, "before", page], [0.15, 1, "error", page],
    [2, 1, "before", bookmark], [2.25, 1, "committed", bookmark], [4.5, 1, "before", clicked],
  ]), [[1, page], [1, clicked]]);
});

test("the hand-over to Yojam does not end the load of the page", async t => {
  assert.deepEqual(await play(t, [
    [0, 1, "before", page], [0.1, 1, "error", "yojam://route?url=x"], [5, 1, "before", page],
  ]), [[1, page]]);
});

test("the pause after a link does not grow with every page", async t => {
  const pages = ["b", "c"].map(name => `https://example.com/${name}`);
  assert.deepEqual(await play(t, [
    [0, 1, "before", page], [0, 2, "before", page], [5, 2, "committed", page],
    [7, 2, "before", pages[0]], [8.5, 2, "committed", pages[0]], [10, 2, "before", pages[1]],
  ]), [[1, page], [2, pages[1]]]);
});

test("Always Route in Firefox asks the native host first, then the tab", async () => {
  // Firefox can drop a yojam:// load when the page arrives at the same moment.
  const link = "https://example.com/search?q=red+shoes";
  const host = chrome.runtime.sendNativeMessage;
  const noHost = async () => { throw new Error("no such host"); };
  // A release before 1.4.0. Its "route" action changes the "+".
  const oldHost = async (_host, { action }) => ({ ok: false, error: `Unknown action: ${action}` });
  for (const [runtime, sendNativeMessage, action, auto] of [
    [FIREFOX, host, "automatic", null], // the host adds "auto"
    [FIREFOX, noHost, undefined, "1"],
    [FIREFOX, oldHost, undefined, "1"],
    [ORION, host, undefined, null],
  ]) {
    browser.runtime = runtime;
    chrome.runtime.sendNativeMessage = sendNativeMessage;
    navigations = [];
    chrome.webNavigation.onBeforeNavigate = event();
    const navigate = await loadWorker();
    resolveSettings({ alwaysRoute: true });
    await route(navigate, 1, link);
    assert.equal(navigations.length, 1);
    assert.equal(navigations[0].action, action);
    const query = new URL(navigations[0].url).searchParams;
    assert.equal(query.get("url"), link);
    assert.equal(query.get("auto"), auto);
  }
});

test("Orion needs no events about the end of a navigation", async t => {
  browser.runtime = ORION;
  let now = 1_000_000;
  t.mock.method(Date, "now", () => now);
  chrome.webNavigation = { onBeforeNavigate: event() };
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  now += 4_000;
  await route(navigate, 1);
  assert.equal(navigations.length, 2);
});

test("a handed back link is forgotten after a minute", async t => {
  let now = 1_000_000;
  t.mock.method(Date, "now", () => now);
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  now += 61_000;
  await route(navigate, 2);
  assert.equal(navigations.length, 2);
});

test("a restarted event page still recognises a handed back link", async () => {
  const session = storageArea();
  chrome.storage.session = session;
  const first = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(first, 1);
  chrome.webNavigation.onBeforeNavigate = event();
  const second = await loadWorker();
  await route(second, 2);
  assert.equal(navigations.length, 1);
  assert.deepEqual(session.data.handoffs, {});
});

const bridge = target =>
  `https://yojam-container.invalid/open?c=Work&u=${encodeURIComponent(target)}`;

test("the container bridge opens only web addresses", async () => {
  browser.runtime = ORION;
  const opened = [];
  browser.contextualIdentities.query = async () => [{ cookieStoreId: "firefox-container-2" }];
  browser.tabs = {
    create: async properties => { opened.push(properties); return { id: 9 }; },
    update: async (id, properties) => opened.push(properties),
    remove: async () => {},
  };
  chrome.tabs.remove = () => {};
  const navigate = await loadWorker();
  for (const target of ["yojam://route?url=https%3A%2F%2Fexample.com", "file:///etc/hosts",
    "about:config", "/options.html"]) {
    await route(navigate, 5, bridge(target));
  }
  assert.deepEqual(opened, []);
  assert.equal(navigations.length, 4);
  assert.ok(navigations.every(n => n.url.endsWith("/container-error.html")));
});

async function loadFirefoxBridge({ siteAccess = true } = {}) {
  const opened = [];
  const access = { granted: siteAccess };
  browser.contextualIdentities.query = async () => [{ cookieStoreId: "firefox-container-2" }];
  browser.tabs = {
    create: async () => ({ id: 9 }),
    update: async (id, properties) => opened.push(properties.url),
    remove: async () => {},
  };
  chrome.tabs.remove = () => {};
  browser.permissions = {
    contains: async ({ origins }) => {
      assert.deepEqual(origins, ["https://yojam-container.invalid/*"]);
      return access.granted;
    },
  };
  chrome.webRequest = { onBeforeRequest: event() };
  const navigate = await loadWorker();
  return { opened, access, navigate, request: chrome.webRequest.onBeforeRequest.listeners[0] };
}

test("Firefox opens a container bridge the app launched", async () => {
  const { opened, navigate, request } = await loadFirefoxBridge();
  const url = bridge("https://example.com/");
  await navigate({ frameId: 0, tabId: 5, url });
  await request({ tabId: 5, url });
  assert.deepEqual(opened, ["https://example.com/"]);
});

test("Always Route leaves the link in its container tab alone", async t => {
  let now = 1_000_000;
  t.mock.method(Date, "now", () => now);
  const { opened, navigate, request } = await loadFirefoxBridge();
  resolveSettings({ alwaysRoute: true });
  const url = bridge("https://example.com");
  await navigate({ frameId: 0, tabId: 5, url });
  await request({ tabId: 5, url });
  assert.deepEqual(opened, ["https://example.com"]);
  await route(navigate, 9, "https://example.com/");
  now += 10_000;
  await route(navigate, 9, "https://example.com/");
  assert.deepEqual(navigations, []);
});

test("a container link that wakes the event page does not erase the stored links", async () => {
  const stored = { [page]: { tabId: 1, expires: Date.now() + 60_000 } };
  const session = storageArea({ handoffs: stored });
  const { get } = session;
  let restore;
  session.get = async keys => {
    await new Promise(resolve => { restore = resolve; });
    return get(keys);
  };
  chrome.storage.session = session;
  const { opened, request } = await loadFirefoxBridge();
  resolveSettings({ alwaysRoute: true });
  await request({ tabId: 5, url: bridge("https://example.com/") });
  assert.deepEqual(opened, ["https://example.com/"]);
  assert.deepEqual(session.data.handoffs, stored);
  restore();
  await new Promise(resolve => setTimeout(resolve));
  assert.deepEqual(session.data.handoffs, stored);
  assert.deepEqual(Object.keys(session.data.loading), ["9"]);
});

test("a link that opened in its container is not awaited any more", async () => {
  const { navigate, request } = await loadFirefoxBridge();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  await request({ tabId: 5, url: bridge(page) });
  await route(navigate, 9);
  await route(navigate, 3);
  assert.deepEqual(navigations.map(({ id }) => id), [1, 3]);
});

test("Firefox refuses a container bridge that a web page requested", async () => {
  const { opened, navigate, request } = await loadFirefoxBridge();
  const url = bridge("https://bank.example/transfer");
  await navigate({ frameId: 0, tabId: 5, url });
  await request({ tabId: 5, url, originUrl: "https://attacker.example/" });
  assert.deepEqual(opened, []);
  // The link must not stay in the tab, where a restart would find it.
  assert.deepEqual(navigations, [{ id: 5, url: "moz-extension://test/container-error.html" }]);
});

test("storing a handoff drops the expired ones", async t => {
  let now = 1_000_000;
  t.mock.method(Date, "now", () => now);
  const session = storageArea({ unrelated: "kept" });
  chrome.storage.session = session;
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1, "https://example.com/old");
  now += 30_000;
  await route(navigate, 2, "https://example.com/recent");
  now += 31_000;
  await route(navigate, 3, "https://example.com/new");
  assert.deepEqual(Object.keys(session.data.handoffs),
    ["https://example.com/recent", "https://example.com/new"]);
  assert.equal(session.data.unrelated, "kept");
});

test("a full handoff store does not stop routing", async () => {
  chrome.storage.session = {
    ...storageArea(),
    set: async () => { throw new Error("QuotaExceededError"); },
  };
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  assert.equal(navigations.length, 1);
});

test("Firefox without site access opens a container bridge on navigation", async () => {
  const { opened, navigate } = await loadFirefoxBridge({ siteAccess: false });
  await navigate({ frameId: 0, tabId: 5, url: bridge("https://example.com/") });
  assert.deepEqual(opened, ["https://example.com/"]);
});

test("Firefox reads site access at each bridge, not once", async () => {
  const { opened, access, navigate } = await loadFirefoxBridge({ siteAccess: false });
  await navigate({ frameId: 0, tabId: 5, url: bridge("https://example.com/one") });
  access.granted = true;
  await navigate({ frameId: 0, tabId: 6, url: bridge("https://example.com/two") });
  assert.deepEqual(opened, ["https://example.com/one"]);
});

test("a link that started Firefox opens from the startup tab", async () => {
  const { opened, navigate } = await loadFirefoxBridge({ siteAccess: false });
  const url = bridge("https://example.com/");
  chrome.tabs.query = async () => [
    { id: 3, discarded: true }, { id: 4 }, { id: 5 },
  ];
  chrome.webNavigation.getFrame = async ({ tabId }) => {
    assert.notEqual(tabId, 3, "a restored, unloaded tab is left alone");
    return { url: tabId === 5 ? url : "about:home" };
  };
  for (const listener of chrome.runtime.onStartup.listeners) await listener();
  assert.deepEqual(opened, ["https://example.com/"]);
  await navigate({ frameId: 0, tabId: 5, url });
  assert.deepEqual(opened, ["https://example.com/"]);
});

test("a repeated navigation event opens one container tab", async () => {
  const { opened, navigate } = await loadFirefoxBridge({ siteAccess: false });
  const url = bridge("https://example.com/");
  await Promise.all([1, 2].map(() => navigate({ frameId: 0, tabId: 5, url })));
  assert.deepEqual(opened, ["https://example.com/"]);
});
