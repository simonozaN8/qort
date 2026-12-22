// Išsiunčia `user_notifications` įrašą į vartotojo įrenginius.
//
// GET  — viešas VAPID raktas naršyklės prenumeratai.
// POST {id} — kviečia DB trigeris. Turinys imamas tik iš DB, o kiekvienas
// įrašas išsiunčiamas vieną kartą, todėl svetimas kvietimas nieko nepakeičia.
import { encrypt, type PushSubscription, vapidHeader, vapidPublicKey } from "./webpush.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
};
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

function db(path: string, init: RequestInit = {}) {
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  return fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/${path}`, {
    ...init,
    headers: {
      apikey: key,
      Authorization: `Bearer ${key}`,
      "Content-Type": "application/json",
      ...init.headers,
    },
  });
}

async function rows<T>(res: Response): Promise<T[]> {
  if (!res.ok) throw new Error(`DB ${res.status}: ${await res.text()}`);
  return await res.json();
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const secret = Deno.env.get("VAPID_PRIVATE_JWK");
  if (!secret) return new Response("VAPID_PRIVATE_JWK nenustatytas", { status: 503, headers: cors });
  const vapid = JSON.parse(secret) as JsonWebKey;
  if (req.method === "GET") return Response.json({ key: vapidPublicKey(vapid) }, { headers: cors });

  try {
    const { id } = await req.json().catch(() => ({}));
    if (!UUID.test(id ?? "")) return new Response("bad id", { status: 400 });

    // Įrašas „pasiimamas“ atomiškai, kad nebūtų siunčiama dukart.
    const [n] = await rows<{
      user_id: string;
      type: string;
      title: string;
      body: string;
      payload: Record<string, unknown> | null;
    }>(
      await db(`user_notifications?id=eq.${id}&pushed_at=is.null&read_at=is.null`, {
        method: "PATCH",
        headers: { Prefer: "return=representation" },
        body: JSON.stringify({ pushed_at: new Date().toISOString() }),
      }),
    );
    if (!n) return Response.json({ sent: 0 });

    const subs = await rows<PushSubscription>(
      await db(`push_subscriptions?user_id=eq.${n.user_id}&select=endpoint,p256dh,auth`),
    );
    const message = JSON.stringify({
      title: n.title,
      body: n.body,
      tag: `${n.type}:${n.payload?.match_id ?? id}`,
    });
    const results = await Promise.allSettled(subs.map(async (sub) => {
      const res = await fetch(sub.endpoint, {
        method: "POST",
        headers: {
          Authorization: await vapidHeader(sub.endpoint, vapid, "https://app.qort.lt"),
          "Content-Encoding": "aes128gcm",
          "Content-Type": "application/octet-stream",
          TTL: "86400",
          Urgency: "high",
        },
        body: await encrypt(message, sub),
      });
      const text = await res.text();
      if (res.status === 404 || res.status === 410) {
        // Vartotojas pranešimus išjungė ar pašalino programėlę.
        await db(`push_subscriptions?endpoint=eq.${encodeURIComponent(sub.endpoint)}`, {
          method: "DELETE",
        });
      }
      if (!res.ok) throw new Error(`${new URL(sub.endpoint).host} ${res.status} ${text.slice(0, 200)}`);
    }));
    for (const r of results) if (r.status === "rejected") console.error(String(r.reason));
    return Response.json({ sent: results.filter((r) => r.status === "fulfilled").length });
  } catch (e) {
    console.error(String(e));
    return new Response("error", { status: 500 });
  }
});
