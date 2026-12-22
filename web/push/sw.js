// Tik pranešimams: programėlės failų nekešuoja ir užklausų neliečia.
self.addEventListener('install', () => self.skipWaiting());

self.addEventListener('push', (event) => {
  let data = {};
  try { data = event.data.json(); } catch (_) {}
  event.waitUntil(self.registration.showNotification(data.title || 'QORT', {
    body: data.body || '',
    tag: data.tag,
    icon: '/icons/Icon-192.png',
    badge: '/icons/Icon-192.png',
  }));
});

// Pagrindiniame puslapyje matyti mačas su „Patvirtinti“ ir „Apskųsti“.
self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    const open = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    if (open.length === 0) return self.clients.openWindow('/');
    open[0].postMessage('qort-open-home');
    return open[0].focus();
  })());
});
