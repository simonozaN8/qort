// Web Push be išorinių bibliotekų: RFC 8291 (aes128gcm) ir RFC 8292 (VAPID).

export type PushSubscription = { endpoint: string; p256dh: string; auth: string };

const utf8 = (s: string) => new TextEncoder().encode(s);

export function b64urlDecode(s: string): Uint8Array<ArrayBuffer> {
  const bin = atob(s.replace(/-/g, "+").replace(/_/g, "/"));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

export function b64url(b: ArrayBuffer | Uint8Array): string {
  const bytes = b instanceof Uint8Array ? b : new Uint8Array(b);
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function concat(...parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

async function hkdf(
  salt: Uint8Array<ArrayBuffer>,
  ikm: Uint8Array<ArrayBuffer>,
  info: Uint8Array<ArrayBuffer>,
  length: number,
) {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(
    await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, key, length * 8),
  );
}

const ecdh = { name: "ECDH", namedCurve: "P-256" };

/// `fixed` — tik testams (RFC pavyzdžio raktai ir druska).
export async function encrypt(
  payload: string,
  sub: Pick<PushSubscription, "p256dh" | "auth">,
  fixed?: { keys: CryptoKeyPair; salt: Uint8Array<ArrayBuffer> },
): Promise<Uint8Array<ArrayBuffer>> {
  const keys = fixed?.keys ??
    await crypto.subtle.generateKey(ecdh, true, ["deriveBits"]) as CryptoKeyPair;
  const salt = fixed?.salt ?? crypto.getRandomValues(new Uint8Array(16));
  const uaPublic = b64urlDecode(sub.p256dh);
  const asPublic = new Uint8Array(await crypto.subtle.exportKey("raw", keys.publicKey));
  const uaKey = await crypto.subtle.importKey("raw", uaPublic, ecdh, false, []);
  const shared = new Uint8Array(
    await crypto.subtle.deriveBits({ name: "ECDH", public: uaKey }, keys.privateKey, 256),
  );
  const ikm = await hkdf(
    b64urlDecode(sub.auth),
    shared,
    concat(utf8("WebPush: info\0"), uaPublic, asPublic),
    32,
  );
  const cek = await hkdf(salt, ikm, utf8("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, utf8("Content-Encoding: nonce\0"), 12);
  const key = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const body = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: "AES-GCM", iv: nonce },
      key,
      concat(utf8(payload), new Uint8Array([2])),
    ),
  );
  const recordSize = new Uint8Array([0, 0, 16, 0]);
  return concat(salt, recordSize, new Uint8Array([asPublic.length]), asPublic, body);
}

/// VAPID antraštė. `privateJwk` — P-256 privatus raktas JWK formatu.
export async function vapidHeader(
  endpoint: string,
  privateJwk: JsonWebKey,
  subject: string,
  now = Date.now(),
): Promise<string> {
  const { d, x, y } = privateJwk;
  const key = await crypto.subtle.importKey(
    "jwk",
    { kty: "EC", crv: "P-256", d, x, y },
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const json = (o: unknown) => b64url(utf8(JSON.stringify(o)));
  const unsigned = `${json({ typ: "JWT", alg: "ES256" })}.${
    json({
      aud: new URL(endpoint).origin,
      exp: Math.floor(now / 1000) + 12 * 3600,
      sub: subject,
    })
  }`;
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    utf8(unsigned),
  );
  return `vapid t=${unsigned}.${b64url(signature)}, k=${vapidPublicKey(privateJwk)}`;
}

export function vapidPublicKey(jwk: JsonWebKey): string {
  return b64url(concat(new Uint8Array([4]), b64urlDecode(jwk.x!), b64urlDecode(jwk.y!)));
}
