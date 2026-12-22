// Naršyklės pranešimai. Kviečiama iš lib/core/push/push_client_web.dart.
(function () {
  const supported = 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  const ios = /iphone|ipad/i.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  const installed = navigator.standalone === true ||
    window.matchMedia('(display-mode: standalone)').matches;

  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.addEventListener('message', (e) => {
      if (e.data === 'qort-open-home') location.href = '/';
    });
  }

  const current = async () => {
    const reg = await navigator.serviceWorker.getRegistration('/push/');
    return reg ? await reg.pushManager.getSubscription() : null;
  };
  const bytes = (key) => Uint8Array.from(
    atob(key.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));

  window.qortPush = {
    // iPhone pranešimus leidžia tik į pradžios ekraną įdėtai programėlei.
    async state() {
      if (ios && !installed) return 'install';
      if (!supported) return 'unsupported';
      if (Notification.permission === 'denied') return 'denied';
      if (Notification.permission !== 'granted') return 'off';
      return (await current()) ? 'on' : 'off';
    },
    // Leidimo prašoma pirmiausia: Safari reikalauja, kad tai vyktų iškart paspaudus.
    async subscribe(keyUrl) {
      if (await Notification.requestPermission() !== 'granted') return null;
      const res = await fetch(keyUrl);
      if (!res.ok) throw new Error('Pranešimų serveris nepasiekiamas');
      const { key } = await res.json();
      const reg = await navigator.serviceWorker.register('/push/sw.js', { scope: '/push/' });
      if (!reg.active) {
        await new Promise((done) => {
          const sw = reg.installing || reg.waiting;
          sw.addEventListener('statechange', () => { if (sw.state === 'activated') done(); });
        });
      }
      const sub = await reg.pushManager.subscribe({
        userVisibleOnly: true, applicationServerKey: bytes(key),
      });
      return JSON.stringify(sub);
    },
    async subscription() {
      const sub = supported ? await current() : null;
      return sub ? JSON.stringify(sub) : null;
    },
    async unsubscribe() {
      const sub = supported ? await current() : null;
      if (sub) await sub.unsubscribe();
    },
  };
})();
