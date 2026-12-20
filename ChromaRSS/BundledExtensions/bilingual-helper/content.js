(() => {
  if (window.top !== window || window.__chromaHelperLoaded) return;
  window.__chromaHelperLoaded = true;

  const DEFAULT_PREFS = {
    showPill: true,
    targetLang: "auto",
    translationOnly: false
  };
  const BATCH_SIZE = 4;
  const SKIP_ANCESTOR_SELECTOR =
    "pre, code, script, style, nav, footer, button, input, textarea, select, .chroma-bilingual-translation, .chroma-pill, .chroma-bilingual-toast";
  const BLOCK_CHILD_SELECTOR = "p, li, blockquote, h1, h2, h3, h4";

  let prefs = { ...DEFAULT_PREFS };
  let pill = null;
  let toast = null;
  let toastTimer = null;
  let active = false;
  let translating = false;
  let resolvedLang = "zh-CN";
  let translatedCount = 0;
  let totalCount = 0;
  let runID = 0;
  const cache = new Map();

  function normalizeText(raw) {
    return (raw || "").replace(/\s+/g, " ").trim();
  }

  function isSkippableText(text) {
    if (text.length < 3) return true;
    if (/^[\d\s.,:;!?%$€£¥+\-*/=()\[\]{}|/\\'"`~^@#&<>]+$/.test(text)) return true;
    if (/^https?:\/\/\S+$/i.test(text)) return true;
    return false;
  }

  function collectTargets() {
    let candidates = [];
    const readerMain = document.querySelector("main.chroma-reader");
    if (readerMain) {
      const titles = Array.from(readerMain.querySelectorAll("h1.chroma-title"));
      const bodyNodes = Array.from(
        readerMain.querySelectorAll(
          "article.chroma-body h1, article.chroma-body h2, article.chroma-body h3, article.chroma-body h4, article.chroma-body p, article.chroma-body li, article.chroma-body blockquote, article.chroma-body figcaption"
        )
      );
      candidates = titles.concat(bodyNodes);
    } else {
      const root = document.querySelector('article, main, [role="main"]') || document.body;
      if (root) {
        candidates = Array.from(root.querySelectorAll("h1, h2, h3, h4, p, li, blockquote, figcaption"));
      }
    }

    const seen = new Set();
    const results = [];
    for (const el of candidates) {
      if (!el || seen.has(el)) continue;
      if (el.closest(SKIP_ANCESTOR_SELECTOR)) continue;
      if (el.querySelector(BLOCK_CHILD_SELECTOR)) continue;
      const text = normalizeText(el.innerText || el.textContent);
      if (isSkippableText(text)) continue;
      seen.add(el);
      results.push({ el, text });
    }
    return results;
  }

  function resolveTargetLang(targets, pref) {
    if (pref === "zh-CN" || pref === "en") return pref;
    let sample = "";
    for (const t of targets) {
      sample += " " + t.text;
      if (sample.length >= 1500) break;
    }
    sample = sample.slice(0, 1500);
    const cjkMatches = sample.match(/[\u4e00-\u9fff]/g);
    const latinMatches = sample.match(/[A-Za-z]/g);
    const cjk = cjkMatches ? cjkMatches.length : 0;
    const latin = latinMatches ? latinMatches.length : 0;
    if (cjk >= 12 && cjk / Math.max(1, cjk + latin) >= 0.22) {
      return "en";
    }
    return "zh-CN";
  }

  function applyTranslationOnlyClass() {
    document.documentElement.classList.toggle("chroma-bilingual-only", active && !!prefs.translationOnly);
  }

  function updatePillState() {
    if (!pill) return;
    pill.classList.toggle("chroma-on", active);
    pill.classList.toggle("chroma-loading", translating);
    pill.setAttribute("aria-pressed", active ? "true" : "false");
    pill.title = active ? "隐藏双语翻译 (Hide Translation)" : "中英双语翻译 (Translate Page)";
  }

  function showToast(message) {
    if (!toast) {
      toast = document.createElement("div");
      toast.className = "chroma-bilingual-toast";
      document.documentElement.appendChild(toast);
    }
    toast.textContent = message;
    toast.classList.add("chroma-show");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      if (toast) toast.classList.remove("chroma-show");
    }, 3200);
  }

  function clearTranslations() {
    runID += 1;
    active = false;
    translating = false;
    translatedCount = 0;
    totalCount = 0;
    document.querySelectorAll(".chroma-bilingual-translation").forEach((n) => n.remove());
    document.querySelectorAll(".chroma-bilingual-has-translation").forEach((n) => {
      n.classList.remove("chroma-bilingual-has-translation");
    });
    document.documentElement.classList.remove("chroma-bilingual-on", "chroma-bilingual-only");
    updatePillState();
  }

  function insertPlaceholder(el, lang) {
    const existingNext = el.nextElementSibling;
    if (existingNext && existingNext.classList.contains("chroma-bilingual-translation")) {
      existingNext.remove();
    }
    const div = document.createElement("div");
    div.className = "chroma-bilingual-translation chroma-bilingual-loading";
    if (el.matches && el.matches("h1.chroma-title")) {
      div.classList.add("chroma-bilingual-title");
    } else if (el.matches && el.matches("h1, h2, h3, h4")) {
      div.classList.add("chroma-bilingual-heading");
    }
    div.setAttribute("lang", lang);
    div.textContent = lang === "en" ? "Translating…" : "翻译中…";
    el.insertAdjacentElement("afterend", div);
    return div;
  }

  function applyResultToNode(sourceEl, node, originalText, translatedText) {
    if (!node || !node.parentNode) return false;
    const cleaned = normalizeText(translatedText);
    if (!cleaned || cleaned.toLowerCase() === originalText.toLowerCase()) {
      node.remove();
      return false;
    }
    node.classList.remove("chroma-bilingual-loading");
    node.textContent = translatedText.trim();
    sourceEl.classList.add("chroma-bilingual-has-translation");
    return true;
  }

  function sendTranslateBatch(items, targetLang) {
    return new Promise((resolve) => {
      try {
        chrome.runtime.sendMessage({ type: "translateBatch", items, targetLang }, (reply) => {
          if (chrome.runtime.lastError || !reply) {
            resolve({
              ok: false,
              results: [],
              error: (chrome.runtime.lastError && chrome.runtime.lastError.message) || "No response"
            });
            return;
          }
          resolve(reply);
        });
      } catch (err) {
        resolve({ ok: false, results: [], error: (err && err.message) || "Message failed" });
      }
    });
  }

  async function startTranslation(forceRestart) {
    if (forceRestart) {
      document.querySelectorAll(".chroma-bilingual-translation").forEach((n) => n.remove());
      document.querySelectorAll(".chroma-bilingual-has-translation").forEach((n) => {
        n.classList.remove("chroma-bilingual-has-translation");
      });
    }

    const targets = collectTargets();
    if (!targets.length) {
      showToast("未找到可翻译的正文段落");
      return getStatus();
    }

    const currentRun = ++runID;
    resolvedLang = resolveTargetLang(targets, prefs.targetLang);
    active = true;
    translating = true;
    translatedCount = 0;
    totalCount = targets.length;
    document.documentElement.classList.add("chroma-bilingual-on");
    applyTranslationOnlyClass();
    updatePillState();

    const entries = targets.map((t, index) => {
      const node = insertPlaceholder(t.el, resolvedLang);
      const cacheKey = `${resolvedLang}::${t.text}`;
      return { id: String(index), el: t.el, text: t.text, node, cacheKey };
    });

    const pending = [];
    for (const entry of entries) {
      if (cache.has(entry.cacheKey)) {
        const cached = cache.get(entry.cacheKey);
        if (applyResultToNode(entry.el, entry.node, entry.text, cached)) {
          translatedCount += 1;
        }
      } else {
        pending.push(entry);
      }
    }

    let firstBatch = true;
    for (let i = 0; i < pending.length; i += BATCH_SIZE) {
      if (currentRun !== runID) return getStatus();
      const slice = pending.slice(i, i + BATCH_SIZE);
      const payload = slice.map((e) => ({ id: e.id, text: e.text }));
      const response = await sendTranslateBatch(payload, resolvedLang);
      if (currentRun !== runID) return getStatus();

      const byID = new Map();
      if (response && Array.isArray(response.results)) {
        for (const r of response.results) {
          byID.set(String(r.id), r);
        }
      }

      let batchSucceeded = 0;
      for (const entry of slice) {
        const r = byID.get(entry.id);
        if (r && r.translated) {
          cache.set(entry.cacheKey, r.translated);
          if (applyResultToNode(entry.el, entry.node, entry.text, r.translated)) {
            translatedCount += 1;
          }
          batchSucceeded += 1;
        } else {
          entry.node.remove();
        }
      }

      if (firstBatch && batchSucceeded === 0 && translatedCount === 0) {
        clearTranslations();
        showToast("翻译失败，请检查网络连接 (Translation failed)");
        return getStatus();
      }
      firstBatch = false;
    }

    if (currentRun === runID) {
      translating = false;
      updatePillState();
    }
    return getStatus();
  }

  function getStatus() {
    return {
      active,
      translationOnly: !!prefs.translationOnly,
      targetLang: prefs.targetLang,
      resolvedLang,
      translating,
      translatedCount,
      totalCount,
      hasPill: !!pill
    };
  }

  function createPill() {
    if (pill) return;
    pill = document.createElement("button");
    pill.className = "chroma-pill";
    pill.type = "button";
    pill.textContent = "文A";
    pill.addEventListener("click", (event) => {
      event.preventDefault();
      event.stopPropagation();
      if (active) {
        clearTranslations();
      } else {
        startTranslation(false);
      }
    });
    updatePillState();
    document.documentElement.appendChild(pill);
  }

  function removePill() {
    if (pill) pill.remove();
    pill = null;
  }

  function savePrefs(partial) {
    prefs = { ...prefs, ...partial };
    try {
      chrome.storage.local.set(partial);
    } catch (_) {}
  }

  chrome.storage.local.get(DEFAULT_PREFS, (stored) => {
    prefs = { ...DEFAULT_PREFS, ...(stored || {}) };
    if (prefs.showPill) createPill();
    applyTranslationOnlyClass();
  });

  chrome.storage.onChanged.addListener((changes) => {
    if (changes.showPill) {
      prefs.showPill = !!changes.showPill.newValue;
      prefs.showPill ? createPill() : removePill();
    }
    if (changes.targetLang && typeof changes.targetLang.newValue === "string") {
      const next = changes.targetLang.newValue;
      if (next !== prefs.targetLang) {
        prefs.targetLang = next;
        if (active) startTranslation(true);
      }
    }
    if (changes.translationOnly) {
      prefs.translationOnly = !!changes.translationOnly.newValue;
      applyTranslationOnlyClass();
    }
  });

  chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
    if (!message || !message.type) return false;

    if (message.type === "toggleTranslatePage" || message.type === "toggleBilingualDemo") {
      if (active) {
        clearTranslations();
        sendResponse(getStatus());
        return false;
      }
      startTranslation(false).then((status) => sendResponse(status));
      return true;
    }

    if (message.type === "toggleOnlyTransation") {
      const nextOnly = typeof message.value === "boolean" ? message.value : !prefs.translationOnly;
      savePrefs({ translationOnly: nextOnly });
      if (!active) {
        startTranslation(false).then((status) => sendResponse(status));
        return true;
      }
      applyTranslationOnlyClass();
      sendResponse(getStatus());
      return false;
    }

    if (message.type === "setTargetLang") {
      const nextLang = ["auto", "zh-CN", "en"].includes(message.targetLang) ? message.targetLang : "auto";
      savePrefs({ targetLang: nextLang });
      if (active) {
        startTranslation(true).then((status) => sendResponse(status));
        return true;
      }
      sendResponse(getStatus());
      return false;
    }

    if (message.type === "getStatus") {
      sendResponse(getStatus());
      return false;
    }

    return false;
  });
})();
