// Tanzeel — IDM-style catcher for Safari: floating download button on videos,
// download-link interception and media discovery for the popup.
(() => {
  "use strict";
  if (window.__tanzeelLoaded) return;
  window.__tanzeelLoaded = true;

  const api = globalThis.browser ?? globalThis.chrome;
  const BLOCKED = ["youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "ytimg.com", "vimeo.com", "vimeocdn.com", "soundcloud.com", "sndcdn.com", "spotify.com", "scdn.co", "music.apple.com", "netflix.com", "nflxvideo.net", "primevideo.com", "disneyplus.com", "hulu.com", "tiktok.com", "tiktokcdn.com", "instagram.com", "cdninstagram.com", "facebook.com", "fbcdn.net"];
  const FILE_EXT = ["mp4", "m4v", "mov", "webm", "mkv", "mp3", "m4a", "aac", "flac", "wav", "zip", "rar", "7z",
    "pdf", "apk", "ipa", "dmg", "iso", "epub", "exe", "msi", "tar", "gz"];
  const MEDIA_EXT = new Set(["mp4", "m4v", "mov", "webm", "mkv", "mp3", "m4a", "aac", "flac", "wav"]);

  const isBlockedHost = (host) => {
    const h = String(host || "").toLowerCase();
    return BLOCKED.some((d) => h === d || h.endsWith("." + d));
  };
  const hostOf = (url) => { try { return new URL(url, location.href).hostname; } catch { return ""; } };
  if (isBlockedHost(location.hostname)) return;

  const AR = (navigator.language || "").toLowerCase().startsWith("ar");
  const T = AR
    ? { pill: "Tanzeel", withApp: "حفظ بواسطة Tanzeel", inSafari: "فتح في Safari", sent: "تم الإرسال إلى Tanzeel", failed: "تعذّر الإرسال — تأكد من تفعيل الإضافة", file: "رابط ملف" }
    : { pill: "Tanzeel", withApp: "Save with Tanzeel", inSafari: "Open in Safari", sent: "Sent to Tanzeel", failed: "Couldn't send — make sure the extension is allowed", file: "File link" };

  // ---------- Discovery ----------
  const found = new Map(); // url -> { url, kind, name, ext }

  const extOf = (url) => {
    try {
      const path = new URL(url, location.href).pathname.toLowerCase();
      const match = path.match(/\.([a-z0-9]{1,5})$/);
      return match ? match[1] : "";
    } catch { return ""; }
  };
  const nameOf = (url) => {
    try {
      const path = new URL(url, location.href).pathname;
      const last = decodeURIComponent(path.split("/").filter(Boolean).pop() || "");
      return last || new URL(url, location.href).hostname;
    } catch { return url; }
  };
  const isStream = (url) => /\.(m3u8|mpd)($|[?#])/i.test(url);

  function remember(rawUrl) {
    if (!rawUrl || typeof rawUrl !== "string") return null;
    let url;
    try { url = new URL(rawUrl, location.href).href; } catch { return null; }
    if (!/^https?:/i.test(url) || isBlockedHost(hostOf(url))) return null;
    if (found.has(url)) return found.get(url);
    let entry = null;
    if (isStream(url)) {
      entry = { url, kind: "stream", name: document.title || nameOf(url), ext: /\.mpd($|[?#])/i.test(url) ? "mpd" : "m3u8" };
    } else {
      const ext = extOf(url);
      if (FILE_EXT.includes(ext)) entry = { url, kind: MEDIA_EXT.has(ext) ? "media" : "file", name: nameOf(url), ext };
    }
    if (entry) found.set(url, entry);
    return entry;
  }

  function scanElements() {
    document.querySelectorAll("video, audio, source").forEach((el) => {
      [el.currentSrc, el.src, el.getAttribute("src")].forEach((src) => {
        if (src && !src.startsWith("blob:")) remember(src);
      });
    });
  }

  function scanResources() {
    try {
      performance.getEntriesByType("resource").forEach((e) => {
        const name = e.name || "";
        if (isStream(name) || FILE_EXT.includes(extOf(name))) remember(name);
      });
    } catch { /* performance API unavailable */ }
  }

  const streams = () => [...found.values()].filter((f) => f.kind === "stream");
  const bestMedia = () => [...found.values()].filter((f) => f.kind === "media").pop() || null;

  // ---------- Sending ----------
  function itemFor(url, kind, title) {
    return { url, kind, title: title || document.title || "", referer: location.href,
      cookie: document.cookie || "", userAgent: navigator.userAgent };
  }

  async function send(items) {
    let reply = null;
    try { reply = await api.runtime.sendMessage({ type: "enqueue", items }); } catch { reply = null; }
    if (reply && reply.ok) {
      toast(T.sent);
      setTimeout(() => { window.location.href = "tanzeel://inbox"; }, 250);
    } else {
      toast(T.failed);
    }
    return reply;
  }

  function downloadForVideo(video) {
    const stream = streams().pop();
    if (stream) return send([itemFor(stream.url, "stream", document.title)]);
    const src = video && (video.currentSrc || video.src);
    if (src && /^https?:/i.test(src)) return send([itemFor(new URL(src, location.href).href, "file", document.title)]);
    scanResources();
    const latest = streams().pop() || bestMedia();
    if (latest) return send([itemFor(latest.url, latest.kind === "stream" ? "stream" : "file", document.title)]);
    toast(T.failed);
  }

  // ---------- UI: toast ----------
  let toastTimer = null;
  function toast(text) {
    let el = document.querySelector(".tanzeel-toast");
    if (!el) {
      el = document.createElement("div");
      el.className = "tanzeel-toast tanzeel-glass";
      el.setAttribute("dir", AR ? "rtl" : "ltr");
      document.documentElement.appendChild(el);
    }
    el.textContent = text;
    el.classList.add("tanzeel-visible");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove("tanzeel-visible"), 2200);
  }

  // ---------- UI: floating pill on videos ----------
  const pills = new Map(); // video -> button

  function makePill(video) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "tanzeel-pill tanzeel-glass";
    button.setAttribute("dir", AR ? "rtl" : "ltr");
    button.setAttribute("aria-label", T.withApp);
    button.innerHTML = '<span class="tanzeel-arrow">⬇</span><span></span>';
    button.lastChild.textContent = T.pill;
    ["click", "touchend"].forEach((type) => button.addEventListener(type, (event) => {
      event.preventDefault();
      event.stopPropagation();
      if (type === "touchend") button.dataset.touched = "1";
      else if (button.dataset.touched) { delete button.dataset.touched; return; }
      downloadForVideo(video);
    }, true));
    document.documentElement.appendChild(button);
    return button;
  }

  function positionPills() {
    document.querySelectorAll("video").forEach((video) => {
      if (!pills.has(video)) pills.set(video, makePill(video));
    });
    pills.forEach((button, video) => {
      const rect = video.getBoundingClientRect();
      const visible = video.isConnected && rect.width >= 200 && rect.height >= 120 &&
        rect.bottom > 0 && rect.top < innerHeight && rect.right > 0 && rect.left < innerWidth;
      if (!visible) {
        button.classList.remove("tanzeel-visible");
        if (!video.isConnected) { button.remove(); pills.delete(video); }
        return;
      }
      const top = Math.max(8, rect.top + 10);
      const side = AR ? Math.max(8, rect.left + 10) : Math.max(8, innerWidth - rect.right + 10);
      button.style.top = top + "px";
      button.style.left = AR ? side + "px" : "auto";
      button.style.right = AR ? "auto" : side + "px";
      button.classList.add("tanzeel-visible");
    });
  }

  let rafPending = false;
  const schedulePosition = () => {
    if (rafPending) return;
    rafPending = true;
    requestAnimationFrame(() => { rafPending = false; positionPills(); });
  };
  addEventListener("scroll", schedulePosition, { passive: true, capture: true });
  addEventListener("resize", schedulePosition, { passive: true });
  document.addEventListener("play", (e) => { if (e.target && e.target.tagName === "VIDEO") { scanElements(); schedulePosition(); } }, true);

  // ---------- UI: download-link sheet ----------
  let catchLinks = true;
  try {
    api.storage.local.get({ catchLinks: true }).then((v) => { catchLinks = v.catchLinks !== false; }, () => {});
    api.storage.onChanged.addListener((changes) => {
      if (changes.catchLinks) catchLinks = changes.catchLinks.newValue !== false;
    });
  } catch { /* storage unavailable */ }

  function closeSheet() {
    const sheet = document.querySelector(".tanzeel-sheet-backdrop");
    if (sheet) sheet.remove();
    document.removeEventListener("keydown", onKey, true);
  }
  function onKey(event) { if (event.key === "Escape") closeSheet(); }

  function showSheet(url) {
    closeSheet();
    const backdrop = document.createElement("div");
    backdrop.className = "tanzeel-sheet-backdrop";
    backdrop.setAttribute("dir", AR ? "rtl" : "ltr");
    const sheet = document.createElement("div");
    sheet.className = "tanzeel-sheet tanzeel-glass";

    const title = document.createElement("div");
    title.className = "tanzeel-sheet-title";
    title.textContent = nameOf(url);
    const subtitle = document.createElement("div");
    subtitle.className = "tanzeel-sheet-subtitle";
    subtitle.textContent = T.file + " · " + hostOf(url);

    const primary = document.createElement("button");
    primary.type = "button";
    primary.className = "tanzeel-button tanzeel-primary";
    primary.textContent = "⬇  " + T.withApp;
    primary.addEventListener("click", () => { closeSheet(); send([itemFor(url, "file", document.title)]); });

    const secondary = document.createElement("button");
    secondary.type = "button";
    secondary.className = "tanzeel-button";
    secondary.textContent = T.inSafari;
    secondary.addEventListener("click", () => { closeSheet(); window.location.href = url; });

    sheet.append(title, subtitle, primary, secondary);
    backdrop.appendChild(sheet);
    backdrop.addEventListener("click", (event) => { if (event.target === backdrop) closeSheet(); });
    document.addEventListener("keydown", onKey, true);
    document.documentElement.appendChild(backdrop);
    requestAnimationFrame(() => backdrop.classList.add("tanzeel-visible"));
  }

  document.addEventListener("click", (event) => {
    if (!catchLinks || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey) return;
    const anchor = event.target && event.target.closest ? event.target.closest("a[href]") : null;
    if (!anchor || anchor.closest(".tanzeel-sheet")) return;
    const href = anchor.href;
    if (!/^https?:/i.test(href) || isBlockedHost(hostOf(href))) return;
    if (!FILE_EXT.includes(extOf(href)) && !anchor.hasAttribute("download")) return;
    event.preventDefault();
    event.stopPropagation();
    remember(href);
    showSheet(href);
  }, true);

  // ---------- Popup bridge ----------
  api.runtime.onMessage.addListener((message, sender, sendResponse) => {
    if (!message) return false;
    if (message.type === "getFound") {
      scanElements();
      scanResources();
      sendResponse({ title: document.title || "", url: location.href, found: [...found.values()],
        page: itemFor(location.href, "file", document.title) });
      return false;
    }
    if (message.type === "openApp") {
      window.location.href = "tanzeel://inbox";
      sendResponse({ ok: true });
      return false;
    }
    return false;
  });

  // ---------- Boot ----------
  scanElements();
  scanResources();
  positionPills();
  setInterval(() => { scanElements(); scanResources(); positionPills(); }, 2000);
  new MutationObserver(schedulePosition).observe(document.documentElement, { childList: true, subtree: true });
})();
