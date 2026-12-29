import { sendToYojam, buildYojamURL, previewInYojam, reportReturn } from "./yojam-bridge.js";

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
// Firefox and its forks, but not Orion, which has some of the same APIs. Orion can
// send the user agent of Firefox.
const isGecko = supportsAutomaticRouting && !!browser.runtime?.getBrowserInfo;

// ---- Always-Route Interception ----

let alwaysRoute = false;
const routedTabs = new Map(); // tabId -> expiry timestamp

// Bridge URL the main app uses when a rule specifies a Firefox or Orion container.
// The app launches the target browser with this URL; the extension intercepts it in
// webNavigation.onBeforeNavigate (before DNS) and re-opens the target in
// the requested container. The host intentionally uses the .invalid TLD
// (RFC 6761) so it never resolves if the extension is absent.
const CONTAINER_BRIDGE_PREFIX = "https://yojam-container.invalid/open";

let handoffs = {}; // URL -> { tabId, expires }
let loading = {}; // tabId -> { url, link: "routed" | "returned", failed, expires }

const ready = supportsAutomaticRouting
  ? Promise.all([
    chrome.storage.local.get("alwaysRoute").then((r) => { alwaysRoute = !!r.alwaysRoute; }),
    restoreState(),
  ])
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

// Links just handed to Yojam. When Yojam sends one back to this browser it
// arrives in another tab and must load, or it would be routed for ever.
const HANDOFF_MS = 60_000;

function takeHandoff(tabId, url) {
  const handoff = handoffs[url];
  if (!handoff || handoff.tabId === tabId || handoff.expires < Date.now()) return false;
  delete handoffs[url];
  return true;
}

// Gecko can report one navigation many times: when the response moves the tab to
// another process, after a redirect with the new address, when it falls back from
// HTTPS, and for its error page. The same error can come before such a report and
// before a new navigation, so after it only the same address counts. In a tab that
// loads a link from Yojam, another address is more likely a redirect than a click.
const LOADING_MS = 300_000; // Gecko waits this long for a server.

function isReportedAgain(tabId, url) {
  const last = loading[tabId];
  return last?.expires > Date.now() &&
    (last.link === "returned" || !last.failed || last.url === url);
}

async function pageArrived({ frameId, tabId, url }) {
  if (frameId !== 0 || url === "about:blank") return;
  await ready;
  if (!loading[tabId]) return;
  // The page of a link can lead on to another address at once.
  if (loading[tabId].link) routedTabs.set(tabId, Date.now() + 3000);
  delete loading[tabId];
  saveState();
}

async function loadFailed({ frameId, tabId, url }) {
  if (frameId !== 0 || !/^https?:/i.test(url)) return;
  await ready;
  if (!loading[tabId]) return;
  // The next report of the same navigation follows at once.
  loading[tabId] = { ...loading[tabId], failed: true, expires: Date.now() + 1000 };
  saveState();
}

// An event page is suspended after 30 s without events. storage.session outlives
// that, but not every browser has it.
async function restoreState() {
  try {
    const stored = await chrome.storage.session.get(["handoffs", "loading"]);
    handoffs = { ...stored.handoffs, ...handoffs };
    loading = { ...stored.loading, ...loading };
  } catch (_) {
    /* nothing to restore */
  }
}

async function saveState() {
  await ready;
  const now = Date.now();
  const current = (entries) =>
    Object.fromEntries(Object.entries(entries).filter(([, entry]) => entry.expires > now));
  handoffs = current(handoffs);
  loading = current(loading);
  try {
    await chrome.storage.session?.set({ handoffs, loading });
  } catch (e) {
    console.warn("Yojam could not store what the tabs load", e);
  }
}

function showContainerError(tabId) {
  chrome.tabs.update(tabId, {
    url: chrome.runtime.getURL("container-error.html"),
  });
}

async function routeNavigation({ frameId, tabId, url }) {
  if (frameId !== 0 || !/^https?:\/\//i.test(url)) return;
  await ready;
  if (!alwaysRoute) return;
  const now = Date.now();
  let link = loading[tabId]?.expires > now ? loading[tabId].link : undefined;
  let route = false;
  if (!(isGecko && isReportedAgain(tabId, url))) {
    if (takeHandoff(tabId, url)) {
      link = "returned";
      if (isGecko) reportReturn(url, getSourceSentinel());
    } else {
      route = !isRoutedRecently(tabId);
    }
  }
  if (route) {
    link = "routed";
    routedTabs.set(tabId, now + 3000);
    handoffs[url] = { tabId, expires: now + HANDOFF_MS };
  }
  if (isGecko) loading[tabId] = { url, link, expires: now + LOADING_MS };
  saveState();
  if (!route) return;
  // In Gecko the tab loads the page as well. The app ignores the link if it has
  // just opened it there.
  const yojamURL = buildYojamURL(url, getSourceSentinel()) + (isGecko ? "&auto=1" : "");
  await chrome.tabs.update(tabId, { url: yojamURL });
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

// Only Gecko says which page started a request, so only Gecko can refuse a
// bridge link from a web page. Orion opens the bridge on navigation instead.
// Gecko reports requests only with site access, which the user can withhold
// or revoke at any time. Without it, the bridge opens on navigation.
async function checksRequestOrigin() {
  return isGecko && browser.permissions.contains({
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
  if (isGecko) {
    chrome.webNavigation.onCommitted.addListener(pageArrived);
    chrome.webNavigation.onCompleted.addListener(pageArrived); // the only end of a download
    chrome.webNavigation.onErrorOccurred.addListener(loadFailed);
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
    delete handoffs[url];
    loading[containerTabId] = { url, link: "returned", expires: Date.now() + LOADING_MS };
    saveState();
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
