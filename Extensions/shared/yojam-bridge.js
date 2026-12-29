/**
 * Yojam Bridge - Shared URL routing logic for browser extensions.
 * Builds yojam://route URLs and handles transport to the main app.
 */

/**
 * Build a yojam:// URL for routing a link to the main app.
 * @param {string} targetURL - The URL to route.
 * @param {string} sourceSentinel - The source app sentinel identifier.
 * @param {string} [container] - Optional Firefox container name to target.
 * @returns {string} The yojam:// URL.
 */
export function buildYojamURL(targetURL, sourceSentinel, container) {
  const params = new URLSearchParams({
    url: targetURL,
    source: sourceSentinel,
  });
  if (container) params.set("container", container);
  // The app reads "+" literally. A literal plus is already %2B here.
  return `yojam://route?${params.toString().replace(/\+/g, "%20")}`;
}

/**
 * Send a request to the native messaging host, and once more if the call fails.
 * Firefox 156 often fails to start a host after some quiet seconds, and starts it
 * when asked again.
 * @param {object} request - The action and its link.
 * @returns {Promise<object>} The reply of the host.
 */
function askHost(request) {
  const ask = () => chrome.runtime.sendNativeMessage("org.yojam.host", request);
  return ask().catch(ask);
}

/**
 * Two-tier transport strategy:
 * 1. Try native messaging (no prompt, bidirectional). In Safari the app extension replies.
 * 2. If native messaging is unavailable, open yojam:// in an active tab
 *    and leave it open so the user can complete the browser's confirmation.
 *
 * @param {string} targetURL - The URL to route.
 * @param {string} sourceSentinel - The source app sentinel identifier.
 * @returns {Promise<"native"|"protocol">} The transport used for the request.
 */
export async function sendToYojam(targetURL, sourceSentinel, container) {
  // Try native messaging first.
  if (typeof chrome !== "undefined" && chrome.runtime?.sendNativeMessage) {
    let response;
    let receivedResponse = false;
    try {
      response = await askHost({
        action: "route",
        url: targetURL,
        source: sourceSentinel,
        container: container || undefined,
      });
      receivedResponse = true;
    } catch (_e) {
      // The host is missing or gave no reply. Fall through to the yojam:// scheme.
      console.warn(
        "Yojam native host unavailable, falling back to yojam:// scheme"
      );
    }

    if (receivedResponse) {
      // A reply means the host handled the request. Retrying through another
      // transport could repeat an action or conceal the host's rejection.
      if (!response || typeof response !== "object" ||
          Array.isArray(response) || typeof response.ok !== "boolean" ||
          (response.error != null && typeof response.error !== "string") ||
          (response.ok && response.error != null)) {
        throw new Error("Yojam returned an invalid response.");
      }
      if (!response.ok) {
        throw new Error(
          typeof response.error === "string" && response.error.trim()
            ? response.error
            : "Yojam could not open this link."
        );
      }
      return "native";
    }
  }

  // Detect Safari for correct sentinel in fallback
  const isSafari =
    typeof chrome !== "undefined" &&
    chrome.runtime?.getURL("/")?.startsWith("safari-web-extension://");
  const effectiveSentinel = isSafari
    ? "com.yojam.source.safari-extension"
    : sourceSentinel;

  // Keep the confirmation visible until the user decides whether to continue.
  const url = buildYojamURL(targetURL, effectiveSentinel, container);
  await chrome.tabs.create({ url, active: true });
  return "protocol";
}

/**
 * Give Yojam a link that a tab of Firefox has begun to load. The tab loads the page
 * as well, and Yojam ignores the link if it has just opened it there.
 * @param {string} targetURL - The URL to route.
 * @param {string} sourceSentinel - The source app sentinel identifier.
 * @param {number} tabId - The tab that loads the link.
 */
export async function routeFromTab(targetURL, sourceSentinel, tabId) {
  const response = await askHost({
    action: "automatic",
    url: targetURL,
    source: sourceSentinel,
  }).catch(() => null);
  // The host of a release before 1.4.0 refuses this action. Its "route" action would
  // take the link, but change each "+" in it.
  if (response?.ok) return;
  // Only the second choice: if the page arrives at the same moment and moves the
  // tab to another process, Firefox drops this load.
  await chrome.tabs.update(tabId, { url: `${buildYojamURL(targetURL, sourceSentinel)}&auto=1` });
}

/**
 * Report a link that was just given to Yojam and now loads in another tab. Only
 * Yojam knows whether it opened that tab. If it did not, the user did, and Yojam
 * routes the link. The host of a release before 1.4.0 refuses this action, and
 * the link then stays where it is.
 * @param {string} targetURL - The link.
 * @param {string} sourceSentinel - The source app sentinel identifier.
 */
export function reportReturn(targetURL, sourceSentinel) {
  askHost({
    action: "returned",
    url: targetURL,
    source: sourceSentinel,
  }).catch(() => {});
}

/**
 * Preview a URL's routing decision without opening it.
 * Returns a RouteDecisionPreview object, or null on failure.
 * @param {string} targetURL - The URL to preview.
 * @param {string} sourceSentinel - The source app sentinel identifier.
 * @returns {Promise<object|null>} The preview object or null.
 */
export async function previewInYojam(targetURL, sourceSentinel) {
  if (
    !(typeof chrome !== "undefined" && chrome.runtime?.sendNativeMessage)
  ) {
    return null;
  }
  try {
    const resp = await Promise.race([
      askHost({
        action: "preview",
        url: targetURL,
        source: sourceSentinel,
      }),
      new Promise((_, rej) =>
        setTimeout(() => rej(new Error("preview timeout")), 1500)
      ),
    ]);
    return resp?.ok === true && resp.preview &&
      typeof resp.preview === "object" && typeof resp.preview.summary === "string"
      ? resp.preview
      : null;
  } catch (_e) {
    return null;
  }
}
