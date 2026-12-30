const pill = document.getElementById("pill");
const only = document.getElementById("only");
const toggle = document.getElementById("toggle");
const status = document.getElementById("status");
const langButtons = Array.from(document.querySelectorAll(".seg-btn"));

let currentLang = "auto";
let isActive = false;

function setSelectedLangButton(lang) {
  currentLang = lang;
  for (const btn of langButtons) {
    btn.classList.toggle("active", btn.dataset.lang === lang);
  }
}

function langLabel(code) {
  if (code === "en") return "English";
  if (code === "zh-CN") return "中文";
  return "中 ⇄ 英";
}

function renderStatus(info) {
  if (!info) return;
  isActive = !!info.active;
  if (info.targetLang) setSelectedLangButton(info.targetLang);
  if (typeof info.translationOnly === "boolean") only.checked = info.translationOnly;

  toggle.textContent = isActive ? "Hide Translation (还原原文)" : "Translate Page (中英双语)";
  toggle.classList.toggle("active", isActive);

  if (isActive) {
    const modeText = info.translationOnly ? "Only" : "Bilingual";
    const dirText = info.targetLang === "auto"
      ? `Auto → ${langLabel(info.resolvedLang)}`
      : `→ ${langLabel(info.resolvedLang)}`;
    const countText = info.totalCount ? ` (${info.translatedCount}/${info.totalCount})` : "";
    status.textContent = `${info.translating ? "Translating" : modeText} · ${dirText}${countText}`;
  } else {
    const dirText = currentLang === "auto" ? "Auto (中 ⇄ 英)" : `→ ${langLabel(currentLang)}`;
    status.textContent = `Ready · ${dirText}`;
  }
}

async function getActiveTab() {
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

async function sendToActiveTab(message) {
  const tab = await getActiveTab();
  if (!tab || typeof tab.id !== "number") {
    status.textContent = "No active article tab.";
    return null;
  }
  return await chrome.tabs.sendMessage(tab.id, message);
}

chrome.storage.local.get({ showPill: true, targetLang: "auto", translationOnly: false }, (v) => {
  pill.checked = !!v.showPill;
  only.checked = !!v.translationOnly;
  setSelectedLangButton(v.targetLang || "auto");
});

pill.addEventListener("change", () => {
  chrome.storage.local.set({ showPill: pill.checked });
});

only.addEventListener("change", async () => {
  chrome.storage.local.set({ translationOnly: only.checked });
  try {
    const reply = await sendToActiveTab({ type: "toggleOnlyTransation", value: only.checked });
    renderStatus(reply);
  } catch (_) {}
});

for (const btn of langButtons) {
  btn.addEventListener("click", async () => {
    const lang = btn.dataset.lang;
    setSelectedLangButton(lang);
    chrome.storage.local.set({ targetLang: lang });
    try {
      const reply = await sendToActiveTab({ type: "setTargetLang", targetLang: lang });
      renderStatus(reply);
    } catch (_) {}
  });
}

toggle.addEventListener("click", async () => {
  toggle.disabled = true;
  status.textContent = isActive ? "Hiding translation…" : "Translating article…";
  try {
    const reply = await sendToActiveTab({ type: "toggleTranslatePage" });
    renderStatus(reply);
  } catch (e) {
    status.textContent = "Couldn't reach this page: " + e.message;
  } finally {
    toggle.disabled = false;
  }
});

(async () => {
  try {
    const reply = await sendToActiveTab({ type: "getStatus" });
    renderStatus(reply);
  } catch (_) {}
})();
