// eRAMHoist service worker
// Tahap 1: app bisa dipasang & tampilan tetap terbuka saat offline.
// Tahap 2: data yang pernah dibuka (baca saja) disimpan, dipakai saat offline.
const CACHE = 'eramhoist-v2';
const DATA = 'eramhoist-data-v1';
const DATA_MAKS = 400; // batas jumlah respon data yang disimpan
const INTI = ['/', '/index.html', '/js/laporan_harian_v2.js', '/manifest.json',
  '/icons/icon-192.png', '/icons/icon-512.png', '/icons/apple-touch-icon.png'];
const CDN = ['cdn.tailwindcss.com', 'cdn.jsdelivr.net', 'fonts.googleapis.com', 'fonts.gstatic.com'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(INTI)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(ks => Promise.all(ks.filter(k => k !== CACHE && k !== DATA).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

// Saat logout: hapus data tersimpan supaya tidak terbaca akun lain di HP yang sama
self.addEventListener('message', e => {
  if (e.data && e.data.type === 'hapus-data') e.waitUntil(caches.delete(DATA));
});

async function rapikanData() {
  const c = await caches.open(DATA);
  const keys = await c.keys();
  for (let i = 0; i < keys.length - DATA_MAKS; i++) await c.delete(keys[i]);
}

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  const lokal = url.origin === self.location.origin;

  // Data Supabase (baca): ambil dari server; kalau gagal (offline) pakai simpanan terakhir.
  if (url.hostname.endsWith('.supabase.co') && url.pathname.startsWith('/rest/v1/')) {
    e.respondWith(fetch(req).then(res => {
      if (res.ok) {
        const c = res.clone();
        e.waitUntil(caches.open(DATA).then(k => k.put(req, c)).then(rapikanData));
      }
      return res;
    }).catch(() => caches.match(req, { cacheName: DATA }).then(hit => {
      if (!hit) throw new Error('offline, data belum pernah dibuka');
      return hit;
    })));
    return;
  }

  if (!lokal && !CDN.includes(url.hostname)) return; // auth, storage, dll: langsung ke jaringan

  if (lokal) {
    e.respondWith(fetch(req).then(res => {
      if (res.ok) { const c = res.clone(); caches.open(CACHE).then(k => k.put(req, c)); }
      return res;
    }).catch(() => caches.match(req).then(r => r || (req.mode === 'navigate' ? caches.match('/index.html') : undefined))));
  } else {
    e.respondWith(caches.match(req).then(hit => {
      const net = fetch(req).then(res => {
        if (res.ok || res.type === 'opaque') { const c = res.clone(); caches.open(CACHE).then(k => k.put(req, c)); }
        return res;
      }).catch(() => hit);
      return hit || net;
    }));
  }
});
