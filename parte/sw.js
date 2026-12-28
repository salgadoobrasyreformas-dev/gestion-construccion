// Service worker de "Mi parte": recibe los avisos, abre la app al tocarlos y
// pide siempre la última versión de la app (así los cambios llegan sin esperar
// a que caduque la caché de GitHub Pages, que es de 10 minutos).
const VERSION = '2026-12-28b';
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET' || new URL(req.url).origin !== self.location.origin) return;
  event.respondWith(fetch(req, { cache: 'no-store' }).catch(() => fetch(req)));
});

self.addEventListener('push', (event) => {
  let d = {};
  try { d = event.data ? event.data.json() : {}; } catch (_) { d = { body: event.data && event.data.text() }; }
  event.waitUntil(self.registration.showNotification(d.title || 'Parte de hoy', {
    body: d.body || 'Rellena tu parte de hoy.',
    icon: 'icono-192.png',
    badge: 'icono-192.png',
    tag: 'parte-diario',
    renotify: true,
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) { if ('focus' in c) return c.focus(); }
    return self.clients.openWindow('./');
  })());
});
