(() => {
  const REQUEST_TIMEOUT_MS = 8000;
  const MAX_CONCURRENCY = 4;

  async function fetchWithTimeout(url) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
    try {
      const response = await fetch(url, {
        method: "GET",
        signal: controller.signal
      });
      if (!response.ok) {
        throw new Error(`HTTP ${response.status}`);
      }
      return await response.json();
    } finally {
      clearTimeout(timer);
    }
  }

  async function translateWithGoogle(text, targetLang) {
    const url =
      "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=" +
      encodeURIComponent(targetLang) +
      "&dt=t&q=" +
      encodeURIComponent(text);
    const data = await fetchWithTimeout(url);
    if (!Array.isArray(data) || !Array.isArray(data[0])) {
      throw new Error("Invalid Google Translate response");
    }
    const translated = data[0]
      .map((seg) => (Array.isArray(seg) && typeof seg[0] === "string" ? seg[0] : ""))
      .join("")
      .trim();
    if (!translated) {
      throw new Error("Empty Google Translate result");
    }
    return translated;
  }

  async function translateWithMyMemory(text, targetLang) {
    const sourceHint = targetLang === "en" ? "zh-CN" : "en";
    const clipped = text.slice(0, 500);
    const url =
      "https://api.mymemory.translated.net/get?q=" +
      encodeURIComponent(clipped) +
      "&langpair=" +
      encodeURIComponent(`${sourceHint}|${targetLang}`);
    const data = await fetchWithTimeout(url);
    const translated = data && data.responseData && typeof data.responseData.translatedText === "string"
      ? data.responseData.translatedText.trim()
      : "";
    if (!translated || data.responseStatus === 403 || data.responseStatus === 429) {
      throw new Error("MyMemory unavailable");
    }
    return translated;
  }

  async function translateSingle(text, targetLang) {
    const cleaned = (text || "").trim();
    if (!cleaned) {
      return { translated: "", error: null };
    }
    try {
      const translated = await translateWithGoogle(cleaned, targetLang);
      return { translated, error: null };
    } catch (googleErr) {
      try {
        const translated = await translateWithMyMemory(cleaned, targetLang);
        return { translated, error: null };
      } catch (fallbackErr) {
        return {
          translated: "",
          error: (fallbackErr && fallbackErr.message) || (googleErr && googleErr.message) || "Translation failed"
        };
      }
    }
  }

  async function translateBatch(items, targetLang) {
    const results = new Array(items.length);
    let cursor = 0;

    async function worker() {
      while (cursor < items.length) {
        const index = cursor++;
        const item = items[index];
        const res = await translateSingle(item.text, targetLang);
        results[index] = {
          id: item.id,
          translated: res.translated,
          error: res.error
        };
      }
    }

    const workers = [];
    const count = Math.min(MAX_CONCURRENCY, items.length);
    for (let i = 0; i < count; i++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    return results;
  }

  async function queryActiveTab() {
    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      if (tabs && tabs.length) return tabs[0];
    } catch (_) {}
    try {
      const tabs = await chrome.tabs.query({ active: true });
      if (tabs && tabs.length) return tabs[0];
    } catch (_) {}
    return null;
  }

  if (chrome.commands && chrome.commands.onCommand) {
    chrome.commands.onCommand.addListener(async (command) => {
      const tab = await queryActiveTab();
      if (!tab || typeof tab.id !== "number") return;
      try {
        await chrome.tabs.sendMessage(tab.id, { type: command });
      } catch (_) {}
    });
  }

  chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
    if (!message || message.type !== "translateBatch") {
      return false;
    }
    const items = Array.isArray(message.items) ? message.items : [];
    const targetLang = message.targetLang === "en" ? "en" : "zh-CN";
    if (!items.length) {
      sendResponse({ ok: true, results: [] });
      return false;
    }
    translateBatch(items, targetLang)
      .then((results) => {
        sendResponse({ ok: true, results });
      })
      .catch((err) => {
        sendResponse({ ok: false, results: [], error: (err && err.message) || "Batch failed" });
      });
    return true;
  });
})();
