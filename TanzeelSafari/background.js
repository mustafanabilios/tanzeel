// Tanzeel — relays caught links from content scripts / popup to the app (native messaging).
const api = globalThis.browser ?? globalThis.chrome;

async function enqueue(items) {
  const clean = (items || []).filter((item) => item && /^https?:\/\//i.test(item.url || ""));
  if (clean.length === 0) return { ok: false, count: 0 };
  try {
    const reply = await api.runtime.sendNativeMessage("application.id", { action: "enqueue", items: clean });
    return reply && typeof reply === "object" ? reply : { ok: true, count: clean.length };
  } catch (error) {
    return { ok: false, count: 0, error: String(error && error.message ? error.message : error) };
  }
}

api.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || message.type !== "enqueue") return false;
  enqueue(message.items).then(sendResponse);
  return true; // async response
});
