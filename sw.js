// Keeps a copy of the prompter so it opens without internet. Uses the newest version whenever it can be reached.
const CACHE = "word-prompter";
const FILES = ["./", "index.html", "Prompter.html", "Show.html", "WordPrompter.zip", "Sample%20Script.docx", "Sample%20Newscast.docx"];

self.addEventListener("install", e => e.waitUntil(
  caches.open(CACHE).then(c => c.addAll(FILES.map(f => new Request(f, { cache: "reload" })))).then(() => self.skipWaiting())));
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));

self.addEventListener("fetch", e => {
  if (e.request.method !== "GET" || !e.request.url.startsWith(self.registration.scope)) return;
  e.respondWith((async () => {
    const cache = await caches.open(CACHE);
    const saved = await cache.match(e.request, { ignoreSearch: true });
    const fresh = fetch(e.request).then(async reply => {
      if (reply.ok) await cache.put(e.request, reply.clone());
      return reply;
    });
    if (!saved) return fresh;
    fresh.catch(() => {});
    // On a weak hotspot, don't wait long when there is a saved copy.
    const slow = new Promise(done => setTimeout(done, 3000, saved));
    return Promise.race([fresh.then(r => r.ok ? r : saved, () => saved), slow]);
  })());
});
