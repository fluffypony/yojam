import { sendToYojam, buildYojamURL, previewInYojam } from "./yojam-bridge.js";

// Detect browser type for sentinel selection
function getSourceSentinel() {
  if (isSafari) return "com.yojam.source.safari-extension";
  if (typeof browser !== "undefined" && browser.runtime?.getBrowserInfo) {
    return "com.yojam.source.firefox-extension";
  }
  return "com.yojam.source.chrome-extension";
}

// Feature-detect Safari (no webNavigation interception support)
const isSafari =
  typeof chrome !== "undefined" &&
  chrome.runtime?.getURL("/")?.startsWith("safari-web-extension://");
const supportsAutomaticRouting = !isSafari &&
  typeof browser !== "undefined" && !!browser.contextualIdentities &&
  !!chrome.webNavigation?.onBeforeNavigate;

// ---- Always-Route Interception ----

let alwaysRoute = false;
const routedTabs = new Map(); // tabId -> expiry timestamp

// Bridge URL the main app uses when a rule specifies a Firefox or Orion container.
// The app launches the target browser with this URL; the extension intercepts it in
// webNavigation.onBeforeNavigate (before DNS) and re-opens the target in
// the requested container. The host intentionally uses the .invalid TLD
// (RFC 6761) so it never resolves if the extension is absent.
const CONTAINER_BRIDGE_PREFIX = "https://yojam-container.invalid/open";

const settingsReady = supportsAutomaticRouting
  ? chrome.storage.local.get("alwaysRoute").then((r) => {
    alwaysRoute = !!r.alwaysRoute;
  })
  : Promise.resolve();
if (supportsAutomaticRouting) {
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === "local" && changes.alwaysRoute) {
      alwaysRoute = !!changes.alwaysRoute.newValue;
    }
  });
}

function isRoutedRecently(tabId) {
  const exp = routedTabs.get(tabId);
  if (!exp) return false;
  if (exp < Date.now()) {
    routedTabs.delete(tabId);
    return false;
  }
  return true;
}

// When the response moves a tab to another process, Firefox commits a blank page
// there and reports the navigation again. A slow server delays that. Until the
// tab commits another page or fails, the same URL is the same navigation.
const PENDING_MS = 60_000;
const pendingNavigations = new Map(); // tabId -> { url, expires }

function isRepeatedReport({ tabId, url }) {
  const pending = pendingNavigations.get(tabId);
  if (pending?.url === url && pending.expires > Date.now()) return true;
  pendingNavigations.set(tabId, { url, expires: Date.now() + PENDING_MS });
  return false;
}

// Links just handed to Yojam. When Yojam sends one back to this browser it
// arrives in another tab and must load, or it would be routed for ever.
// storage.session outlives a suspended event page; not every browser has it.
const HANDOFF_MS = 60_000;
const memory = new Map();
const handoffs = chrome.storage?.session ?? {
  get: async (key) =>
    key === null ? Object.fromEntries(memory) : { [key]: memory.get(key) },
  set: async (values) => Object.entries(values).forEach(([k, v]) => memory.set(k, v)),
  remove: async (keys) => [keys].flat().forEach((key) => memory.delete(key)),
};

async function takeHandoff(tabId, url) {
  const key = `handoff:${url}`;
  const handoff = (await handoffs.get(key))[key];
  if (!handoff || handoff.tabId === tabId || handoff.expires < Date.now()) return false;
  await handoffs.remove(key);
  return true;
}

// Most links never come back, so each new one clears out the expired.
async function rememberHandoff(tabId, url) {
  const now = Date.now();
  try {
    const stored = await handoffs.get(null);
    const expired = Object.keys(stored).filter(
      (key) => key.startsWith("handoff:") && stored[key].expires < now);
    if (expired.length) await handoffs.remove(expired);
    await handoffs.set({ [`handoff:${url}`]: { tabId, expires: now + HANDOFF_MS } });
  } catch (e) {
    console.warn("Yojam could not remember a routed link", e);
  }
}

function showContainerError(tabId) {
  chrome.tabs.update(tabId, {
    url: chrome.runtime.getURL("container-error.html"),
  });
}

async function routeNavigation(d) {
  if (d.frameId !== 0 || !/^https?:\/\//i.test(d.url)) return;
  if (isRepeatedReport(d)) return;
  await settingsReady;
  if (!alwaysRoute) return;
  if (await takeHandoff(d.tabId, d.url)) return;
  if (isRoutedRecently(d.tabId)) return;

  routedTabs.set(d.tabId, Date.now() + 3000);
  await rememberHandoff(d.tabId, d.url);
  const yojamURL = buildYojamURL(d.url, getSourceSentinel());
  await chrome.tabs.update(d.tabId, { url: yojamURL });
}

// One navigation can be reported twice: by a process switch, or by both the
// startup scan and an event.
const openedBridges = new Map(); // "tabId url" -> expiry timestamp

async function openBridge(d) {
  const key = `${d.tabId} ${d.url}`;
  if (openedBridges.get(key) > Date.now()) return;
  openedBridges.set(key, Date.now() + 3000);
  try {
    const parsed = new URL(d.url);
    const container = parsed.searchParams.get("c");
    const target = parsed.searchParams.get("u");
    if (container && /^https?:\/\//i.test(target)) {
      const ok = await openInContainer(target, container);
      if (ok) {
        chrome.tabs.remove(d.tabId);
      } else {
        // Fail closed: never load the target outside its requested
        // container when the identity is missing or unavailable.
        showContainerError(d.tabId);
      }
    } else {
      showContainerError(d.tabId);
    }
  } catch (_) {
    showContainerError(d.tabId);
  }
}

// Only Firefox says which page started a request, so only Firefox can refuse a
// bridge link from a web page. Orion opens the bridge on navigation instead.
const isFirefox = supportsAutomaticRouting && browser.runtime?.getBrowserInfo
  ? browser.runtime.getBrowserInfo().then((info) => info.name === "Firefox")
  : Promise.resolve(false);

// Firefox reports requests only with site access, which the user can withhold
// or revoke at any time. Without it, the bridge opens on navigation.
async function checksRequestOrigin() {
  return (await isFirefox) && browser.permissions.contains({
    origins: [`${new URL(CONTAINER_BRIDGE_PREFIX).origin}/*`],
  });
}

// A link that starts Firefox loads before the extension does, so no event
// reports it. Restored tabs that have not loaded are left alone.
async function openStartupBridges() {
  for (const tab of await chrome.tabs.query({})) {
    if (tab.discarded) continue;
    const frame = await chrome.webNavigation.getFrame({ tabId: tab.id, frameId: 0 });
    if (frame?.url.startsWith(CONTAINER_BRIDGE_PREFIX)) {
      await openBridge({ tabId: tab.id, url: frame.url });
    }
  }
}

// Chromium routes only explicit actions. Firefox/Orion retain their bridge
// and navigation routing; Safari has no webNavigation interception support.
if (supportsAutomaticRouting) {
  chrome.runtime.onStartup.addListener(openStartupBridges);

  chrome.webNavigation.onBeforeNavigate.addListener(async (d) => {
    if (d.frameId !== 0) return; // top-frame only

    // Container bridge: app-initiated Firefox or Orion container open request.
    if (d.url.startsWith(CONTAINER_BRIDGE_PREFIX)) {
      if (!(await checksRequestOrigin())) await openBridge(d);
      return;
    }

    await routeNavigation(d);
  });
  for (const end of [chrome.webNavigation.onCommitted, chrome.webNavigation.onErrorOccurred]) {
    end.addListener((d) => {
      if (d.frameId === 0 && d.url !== "about:blank") pendingNavigations.delete(d.tabId);
    });
  }

  // Yojam's own launches have no originUrl. A refused link must not stay in
  // the tab, where the next startup scan would take it for one of those.
  chrome.webRequest?.onBeforeRequest.addListener(async (d) => {
    if (!(await checksRequestOrigin())) return;
    if (d.originUrl) showContainerError(d.tabId);
    else await openBridge(d);
  }, { urls: [`${CONTAINER_BRIDGE_PREFIX}*`], types: ["main_frame"] });
}

// ---- Context Menus ----

async function ensureContextMenus() {
  await chrome.contextMenus.removeAll();
  chrome.contextMenus.create({
    id: "open-link-in-yojam",
    title: "Open Link in Yojam",
    contexts: ["link"],
  });
  chrome.contextMenus.create({
    id: "open-page-in-yojam",
    title: "Open Page in Yojam",
    contexts: ["page"],
  });
}
chrome.runtime.onInstalled.addListener(ensureContextMenus);
chrome.runtime.onStartup.addListener(ensureContextMenus);

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  let url = null;
  if (info.menuItemId === "open-link-in-yojam" && info.linkUrl) {
    url = info.linkUrl;
  } else if (info.menuItemId === "open-page-in-yojam" && tab?.url) {
    url = tab.url;
  }

  if (
    url &&
    (url.startsWith("http://") ||
      url.startsWith("https://") ||
      url.startsWith("tel:"))
  ) {
    await sendToYojam(url, getSourceSentinel());
  }
});

// ---- Keyboard Shortcut ----

chrome.commands.onCommand.addListener(async (command) => {
  if (command === "open-in-yojam") {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (tab?.url && (tab.url.startsWith("http://") || tab.url.startsWith("https://"))) {
      await sendToYojam(tab.url, getSourceSentinel());
    }
  }
});

// ---- Container Support (Firefox and Orion) ----

// Open a URL in a specific contextual identity. No-op when the API is unavailable.
async function openInContainer(url, containerName) {
  if (typeof browser === "undefined" || !browser.contextualIdentities) {
    return false;
  }
  let containerTabId;
  try {
    const matches = await browser.contextualIdentities.query({ name: containerName });
    if (!matches || matches.length === 0) return false;
    // Create the contextual tab before navigating so it can be marked as
    // already routed. This prevents Always Route from intercepting the new
    // target tab and replacing it with another yojam:// request.
    const tab = await browser.tabs.create({
      url: "about:blank",
      cookieStoreId: matches[0].cookieStoreId,
    });
    if (typeof tab?.id !== "number") return false;
    containerTabId = tab.id;
    routedTabs.set(containerTabId, Date.now() + 3000);
    await browser.tabs.update(containerTabId, { url });
    return true;
  } catch (e) {
    if (typeof containerTabId === "number") {
      routedTabs.delete(containerTabId);
      try {
        await browser.tabs.remove(containerTabId);
      } catch (_) {
        /* the failed tab may already be gone */
      }
    }
    return false;
  }
}

async function listContainers() {
  if (typeof browser === "undefined" || !browser.contextualIdentities) {
    return [];
  }
  try {
    const all = await browser.contextualIdentities.query({});
    return all.map((c) => ({ name: c.name, cookieStoreId: c.cookieStoreId, color: c.color }));
  } catch (e) {
    return [];
  }
}

// ---- Popup / Options Messages ----

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message.action === "preview" && message.url) {
    previewInYojam(message.url, getSourceSentinel())
      .then((preview) => sendResponse({ ok: preview !== null, preview }));
    return true;
  }
  if (message.action === "route" && message.url) {
    sendToYojam(message.url, getSourceSentinel(), message.container)
      .then((transport) => sendResponse({ ok: true, transport }))
      .catch((e) => sendResponse({ ok: false, error: e.message || String(e) }));
    return true; // async response
  }
  if (message.action === "open_in_container" && message.url && message.container) {
    openInContainer(message.url, message.container)
      .then((ok) => sendResponse({ ok }))
      .catch((e) => sendResponse({ ok: false, error: String(e) }));
    return true;
  }
  if (message.action === "list_containers") {
    listContainers()
      .then((containers) => sendResponse({ ok: true, containers }))
      .catch((e) => sendResponse({ ok: false, error: String(e) }));
    return true;
  }
});
