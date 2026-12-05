// Tanzeel — toolbar popup: lists what the page offers and sends it to the app.
(() => {
  "use strict";
  const api = globalThis.browser ?? globalThis.chrome;
  const BLOCKED = ["youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "ytimg.com", "vimeo.com", "vimeocdn.com", "soundcloud.com", "sndcdn.com", "spotify.com", "scdn.co", "music.apple.com", "netflix.com", "nflxvideo.net", "primevideo.com", "disneyplus.com", "hulu.com", "tiktok.com", "tiktokcdn.com", "instagram.com", "cdninstagram.com", "facebook.com", "fbcdn.net"];
  const AR = (navigator.language || "").toLowerCase().startsWith("ar");
  const T = AR ? {
    found: (n) => n === 1 ? "تم العثور على ملف واحد" : "تم العثور على " + n + " ملفات",
    none: "ما لقينا فيديو أو ملف بهالصفحة لسا. شغّل الفيديو وارجع افتح القائمة.",
    blocked: "هالمنصة ما بتسمح بحفظ محتواها، فالإضافة متوقفة هون.",
    download: "حفظ", quality: "اختر الجودة", all: "حفظ الكل", page: "إرسال رابط الصفحة إلى Tanzeel",
    toggle: "التقاط روابط الملفات تلقائياً", sending: "جارٍ الإرسال…", sent: "تم — جارٍ فتح Tanzeel",
    failed: "تعذّر الإرسال. تأكد إن الإضافة مسموحة لهالموقع.", stream: "فيديو بث · جودات متعددة",
    media: "ملف وسائط", file: "ملف"
  } : {
    found: (n) => n === 1 ? "1 item found" : n + " items found",
    none: "Nothing caught on this page yet. Play the video, then open this menu again.",
    blocked: "This platform doesn't allow saving its content, so Tanzeel stays off here.",
    download: "Save", quality: "Choose quality", all: "Save all", page: "Send page link to Tanzeel",
    toggle: "Catch file links automatically", sending: "Sending…", sent: "Done — opening Tanzeel",
    failed: "Couldn't send. Make sure the extension is allowed on this site.", stream: "Stream · multiple qualities",
    media: "Media file", file: "File"
  };

  const $ = (id) => document.getElementById(id);
  document.documentElement.setAttribute("dir", AR ? "rtl" : "ltr");
  document.documentElement.setAttribute("lang", AR ? "ar" : "en");
  $("downloadAll").textContent = T.all;
  $("sendPage").textContent = T.page;
  $("toggleText").textContent = T.toggle;
  $("blockedText").textContent = T.blocked;
  $("emptyText").textContent = T.none;

  const isBlockedHost = (host) => {
    const h = String(host || "").toLowerCase();
    return BLOCKED.some((d) => h === d || h.endsWith("." + d));
  };

  let tab = null;
  let page = null;
  let items = [];

  function status(text) { $("status").textContent = text || ""; }

  async function openApp() {
    try {
      await api.tabs.sendMessage(tab.id, { type: "openApp" });
    } catch {
      try { await api.tabs.update(tab.id, { url: "tanzeel://inbox" }); } catch { /* ignore */ }
    }
    setTimeout(() => window.close(), 400);
  }

  async function send(list) {
    status(T.sending);
    let reply = null;
    try { reply = await api.runtime.sendMessage({ type: "enqueue", items: list }); } catch { reply = null; }
    if (reply && reply.ok) {
      status(T.sent);
      openApp();
    } else {
      status(T.failed);
    }
  }

  const payload = (entry) => ({
    url: entry.url,
    kind: entry.kind === "stream" ? "stream" : "file",
    title: (page && page.title) || entry.name || "",
    referer: page ? page.referer : "",
    cookie: page ? page.cookie : "",
    userAgent: page ? page.userAgent : navigator.userAgent
  });

  const icons = { stream: "▶︎", media: "♫", file: "⬇︎" };

  function render() {
    const list = $("list");
    list.textContent = "";
    items.forEach((entry) => {
      const li = document.createElement("li");
      li.className = "glass row";
      const icon = document.createElement("div");
      icon.className = "row-icon";
      icon.textContent = entry.kind === "stream" ? icons.stream : (entry.kind === "media" ? icons.media : icons.file);
      const text = document.createElement("div");
      text.className = "row-text";
      const name = document.createElement("div");
      name.className = "row-name";
      name.textContent = entry.name || entry.url;
      const meta = document.createElement("div");
      meta.className = "row-meta";
      meta.textContent = entry.kind === "stream" ? T.stream : ((entry.ext || "").toUpperCase() + " · " + (entry.kind === "media" ? T.media : T.file));
      text.append(name, meta);
      const button = document.createElement("button");
      button.className = "btn small primary";
      button.textContent = entry.kind === "stream" ? T.quality : T.download;
      button.addEventListener("click", () => send([payload(entry)]));
      li.append(icon, text, button);
      list.appendChild(li);
    });
    $("subtitle").textContent = items.length ? T.found(items.length) : ((page && page.title) || "");
    $("empty").hidden = items.length > 0;
    $("downloadAll").hidden = items.filter((e) => e.kind !== "stream").length < 2;
  }

  $("downloadAll").addEventListener("click", () => send(items.filter((e) => e.kind !== "stream").map(payload)));
  $("sendPage").addEventListener("click", () => {
    if (!tab || !/^https?:/i.test(tab.url || "")) return;
    send([payload({ url: tab.url, kind: "file", name: tab.title })]);
  });

  const toggle = $("catchLinks");
  api.storage.local.get({ catchLinks: true }).then((v) => { toggle.checked = v.catchLinks !== false; }, () => {});
  toggle.addEventListener("change", () => { api.storage.local.set({ catchLinks: toggle.checked }); });

  async function load() {
    try {
      const tabs = await api.tabs.query({ active: true, currentWindow: true });
      tab = tabs && tabs[0];
    } catch { tab = null; }
    if (!tab) { render(); return; }

    let host = "";
    try { host = new URL(tab.url || "").hostname; } catch { host = ""; }
    if (isBlockedHost(host)) {
      $("blocked").hidden = false;
      $("content").hidden = true;
      $("subtitle").textContent = host;
      return;
    }

    try {
      const reply = await api.tabs.sendMessage(tab.id, { type: "getFound" });
      if (reply) {
        page = Object.assign({ title: reply.title }, reply.page || {});
        const streams = reply.found.filter((e) => e.kind === "stream");
        const others = reply.found.filter((e) => e.kind !== "stream");
        items = streams.slice(-1).concat(others);
      }
    } catch {
      page = { title: tab.title || "", referer: tab.url || "", cookie: "", userAgent: navigator.userAgent };
    }
    render();
  }

  load();
})();
