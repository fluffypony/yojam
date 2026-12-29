import assert from "node:assert/strict";
import { afterEach, beforeEach, test } from "node:test";

const event = () => ({ listeners: [], addListener(listener) { this.listeners.push(listener); } });
let resolveSettings;
let navigations;
let sequence = 0;

beforeEach(() => {
  navigations = [];
  globalThis.browser = { contextualIdentities: { query: async () => [] } };
  const settings = new Promise(resolve => { resolveSettings = resolve; });
  globalThis.chrome = {
    runtime: { getURL: path => `moz-extension://test/${path}`,
      onStartup: event(), onInstalled: event(), onMessage: event(),
      sendNativeMessage: async () => ({ ok: true }) },
    storage: { local: { get: () => settings }, onChanged: event() },
    webNavigation: { onBeforeNavigate: event(), onCommitted: event(), onErrorOccurred: event() },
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
  chrome.runtime.getURL = path => `chrome-extension://test/${path}`;
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: false });
  await navigate({ frameId: 0, tabId: 5,
    url: "https://yojam-container.invalid/open?c=Missing&u=https%3A%2F%2Fexample.com" });
  assert.deepEqual(navigations, [{ id: 5, url: "chrome-extension://test/container-error.html" }]);
});

const route = (navigate, tabId, url = "https://example.com/work") =>
  navigate({ frameId: 0, tabId, url });
const storageArea = (data = {}) => ({
  data,
  get: async key => (key === null ? { ...data } : key in data ? { [key]: data[key] } : {}),
  set: async values => Object.assign(data, values),
  remove: async keys => { for (const key of [keys].flat()) delete data[key]; },
});

test("a link Yojam hands back loads in its new tab, once", async () => {
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  await route(navigate, 2);
  assert.equal(navigations.length, 1);
  await route(navigate, 3);
  assert.equal(navigations.length, 2);
});

// When the response moves the tab to another process, Firefox commits a blank page
// there and reports the navigation again, however long the server takes.
test("a navigation that is reported twice is routed once", async t => {
  let now = 1_000_000;
  t.mock.method(Date, "now", () => now);
  const navigate = await loadWorker();
  resolveSettings({ alwaysRoute: true });
  await route(navigate, 1);
  await route(navigate, 2);
  now += 10_000;
  for (const tabId of [1, 2]) {
    chrome.webNavigation.onCommitted.listeners[0]({ frameId: 0, tabId, url: "about:blank" });
    await route(navigate, tabId);
  }
  assert.equal(navigations.length, 1);
});

for (const end of ["onCommitted", "onErrorOccurred"]) {
  test(`the same link in the original tab is routed again after ${end}`, async t => {
    let now = 1_000_000;
    t.mock.method(Date, "now", () => now);
    const navigate = await loadWorker();
    resolveSettings({ alwaysRoute: true });
    await route(navigate, 1);
    chrome.webNavigation[end].listeners[0](
      { frameId: 0, tabId: 1, url: "https://example.com/work" });
    now += 4_000;
    await route(navigate, 1);
    assert.equal(navigations.length, 2);
  });
}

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
  assert.deepEqual(session.data, {});
});

const bridge = target =>
  `https://yojam-container.invalid/open?c=Work&u=${encodeURIComponent(target)}`;

test("the container bridge opens only web addresses", async () => {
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
  browser.runtime = { getBrowserInfo: async () => ({ name: "Firefox" }) };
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
  assert.deepEqual(Object.keys(session.data).sort(), ["handoff:https://example.com/new",
    "handoff:https://example.com/recent", "unrelated"]);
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
