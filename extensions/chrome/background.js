const HOST_NAME = "io.github.adonis0123.glossa";
const MENU_TRANSLATE_SELECTION = "keyling-translate-selection";
const MENU_TRANSLATE_IMAGE = "keyling-translate-image";
const MAX_IMAGE_BYTES = 16 * 1024 * 1024;

let lastError = null;
let badgeTimer = null;

function rebuildContextMenus() {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: MENU_TRANSLATE_SELECTION,
      title: chrome.i18n.getMessage("menuTranslateSelection"),
      contexts: ["selection"]
    });
    chrome.contextMenus.create({
      id: MENU_TRANSLATE_IMAGE,
      title: chrome.i18n.getMessage("menuTranslateImage"),
      contexts: ["image"]
    });
  });
}

chrome.runtime.onInstalled.addListener(rebuildContextMenus);
chrome.runtime.onStartup.addListener(rebuildContextMenus);

function flashErrorBadge(message) {
  lastError = message || "Could not reach Keyling.";
  chrome.action.setBadgeBackgroundColor({ color: "#DC2626" });
  chrome.action.setBadgeText({ text: "!" });
  if (badgeTimer) {
    clearTimeout(badgeTimer);
  }
  badgeTimer = setTimeout(() => {
    chrome.action.setBadgeText({ text: "" });
    badgeTimer = null;
  }, 4500);
}

function clearErrorBadge() {
  lastError = null;
  if (badgeTimer) {
    clearTimeout(badgeTimer);
    badgeTimer = null;
  }
  chrome.action.setBadgeText({ text: "" });
}

function sendNative(payload) {
  return new Promise((resolve, reject) => {
    chrome.runtime.sendNativeMessage(HOST_NAME, payload, (response) => {
      if (chrome.runtime.lastError) {
        reject(new Error(chrome.runtime.lastError.message));
        return;
      }
      if (!response || response.ok !== true) {
        reject(new Error(response?.error || "Keyling rejected the request."));
        return;
      }
      resolve(response);
    });
  });
}

function arrayBufferToBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  const chunkSize = 0x8000;
  let binary = "";
  for (let i = 0; i < bytes.length; i += chunkSize) {
    const slice = bytes.subarray(i, Math.min(i + chunkSize, bytes.length));
    binary += String.fromCharCode.apply(null, slice);
  }
  return btoa(binary);
}

function normalizeMimeType(raw, fallbackUrl) {
  const cleaned = (raw || "").split(";")[0].trim().toLowerCase();
  if (cleaned.startsWith("image/")) {
    return cleaned;
  }
  const lowerUrl = (fallbackUrl || "").toLowerCase();
  if (lowerUrl.includes(".jpg") || lowerUrl.includes(".jpeg")) return "image/jpeg";
  if (lowerUrl.includes(".webp")) return "image/webp";
  if (lowerUrl.includes(".gif")) return "image/gif";
  if (lowerUrl.includes(".bmp")) return "image/bmp";
  return "image/png";
}

async function fetchImagePayload(srcUrl) {
  if (!srcUrl) {
    throw new Error("Image URL was empty.");
  }

  const dataMatch = /^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$/i.exec(srcUrl);
  if (dataMatch) {
    const mimeType = dataMatch[1].toLowerCase();
    const imageBase64 = dataMatch[2].replace(/\s+/g, "");
    const approxBytes = Math.floor((imageBase64.length * 3) / 4);
    if (approxBytes === 0 || approxBytes > MAX_IMAGE_BYTES) {
      throw new Error("Image exceeds the 16 MB limit.");
    }
    return { mimeType, imageBase64 };
  }

  if (!/^https?:\/\//i.test(srcUrl)) {
    throw new Error("Unsupported image URL scheme.");
  }

  const response = await fetch(srcUrl, { credentials: "include" });
  if (!response.ok) {
    throw new Error(`Failed to fetch image (HTTP ${response.status}).`);
  }

  const contentLength = Number(response.headers.get("content-length") || "0");
  if (contentLength > MAX_IMAGE_BYTES) {
    throw new Error("Image exceeds the 16 MB limit.");
  }

  const buffer = await response.arrayBuffer();
  if (buffer.byteLength === 0 || buffer.byteLength > MAX_IMAGE_BYTES) {
    throw new Error("Image is empty or exceeds the 16 MB limit.");
  }

  const mimeType = normalizeMimeType(response.headers.get("content-type"), srcUrl);
  return {
    mimeType,
    imageBase64: arrayBufferToBase64(buffer)
  };
}

chrome.contextMenus.onClicked.addListener(async (info) => {
  try {
    if (info.menuItemId === MENU_TRANSLATE_SELECTION) {
      const text = (info.selectionText || "").trim();
      if (!text) return;
      await sendNative({ action: "translateText", text });
      clearErrorBadge();
      return;
    }

    if (info.menuItemId === MENU_TRANSLATE_IMAGE) {
      const { mimeType, imageBase64 } = await fetchImagePayload(info.srcUrl);
      await sendNative({ action: "translateImage", mimeType, imageBase64 });
      clearErrorBadge();
    }
  } catch (err) {
    flashErrorBadge(err instanceof Error ? err.message : String(err));
  }
});

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type !== "pingKeyling") {
    return false;
  }

  sendNative({ action: "ping" })
    .then((res) => {
      sendResponse({ ok: true, running: Boolean(res.running), version: res.version || "", lastError });
    })
    .catch((err) => {
      sendResponse({ ok: false, error: err instanceof Error ? err.message : String(err), lastError });
    });

  return true;
});
