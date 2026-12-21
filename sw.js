// eRAMHoist service worker - Tahap 1 (app bisa dipasang & tetap terbuka saat offline)
// Data Supabase TIDAK di-cache di sini: selalu ambil langsung dari server.
const CACHE = 'eramhoist-v1';
const INTI = ['/', '/index.html', '/js/laporan_harian_v2.js', '/manifest.json',
  '/icons/icon-192.png', '/icons/icon-512.png', '/icons/apple-touch-icon.png'];
const CDN = ['cdn.tailwindcss.com', 'cdn.jsdelivr.net', 'fonts.googleapis.com', 'fonts.gstatic.com'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(INTI)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});
self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  const lokal = url.origin === self.location.origin;
  if (!lokal && !CDN.includes(url.hostname)) return; // Supabase dll: langsung ke jaringan

  if (lokal) {
    // Network-first: kalau online selalu versi terbaru, kalau offline pakai simpanan.
    e.respondWith(fetch(req).then(res => {
      if (res.ok) { const c = res.clone(); caches.open(CACHE).then(k => k.put(req, c)); }
      return res;
    }).catch(() => caches.match(req).then(r => r || (req.mode === 'navigate' ? caches.match('/index.html') : undefined))));
  } else {
    // CDN: pakai simpanan dulu, perbarui di belakang.
    e.respondWith(caches.match(req).then(hit => {
      const net = fetch(req).then(res => {
        if (res.ok || res.type === 'opaque') { const c = res.clone(); caches.open(CACHE).then(k => k.put(req, c)); }
        return res;
      }).catch(() => hit);
      return hit || net;
    }));
  }
});
