// node --test test/push/webpush_test.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { b64url, b64urlDecode, encrypt, vapidHeader, vapidPublicKey } from '../../supabase/functions/send-push/webpush.ts';

test('šifravimas sutampa su RFC 8291 pavyzdžiu', async () => {
  const pub = 'BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8';
  const raw = b64urlDecode(pub);
  const ec = { name: 'ECDH', namedCurve: 'P-256' };
  const jwk = { kty: 'EC', crv: 'P-256', x: b64url(raw.slice(1, 33)), y: b64url(raw.slice(33)) };
  const keys = {
    publicKey: await crypto.subtle.importKey('raw', raw, ec, true, []),
    privateKey: await crypto.subtle.importKey('jwk',
      { ...jwk, d: 'yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw' }, ec, false, ['deriveBits']),
  };
  const out = await encrypt('When I grow up, I want to be a watermelon', {
    p256dh: 'BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4',
    auth: 'BTBZMqHH6r4Tts7J_aSIgg',
  }, { keys, salt: b64urlDecode('DGv6ra1nlYgDCS1FRnbzlw') });
  assert.equal(b64url(out),
    'DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN');
});

test('VAPID parašas tikras, skirtas tarnybai ir galioja trumpiau nei parą', async () => {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const jwk = await crypto.subtle.exportKey('jwk', pair.privateKey);
  const header = await vapidHeader('https://web.push.apple.com/abc', jwk, 'https://app.qort.lt', 0);
  const [, jwt, k] = header.match(/^vapid t=(.+), k=(.+)$/);
  const [h, p, s] = jwt.split('.');
  assert.ok(await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, pair.publicKey,
    b64urlDecode(s), new TextEncoder().encode(`${h}.${p}`)));
  assert.deepEqual(JSON.parse(atob(p)), { aud: 'https://web.push.apple.com', exp: 43200, sub: 'https://app.qort.lt' });
  assert.equal(k, vapidPublicKey(jwk));
  assert.equal(b64urlDecode(k).length, 65);
});
