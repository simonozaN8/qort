import "@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

// AI vizualų studija: Gemini ekrano specifikacijos generavimas serveryje.
// GEMINI_API_KEY laikomas tik Supabase secrets — klientas jo niekada nemato.
// Prieiga: tik super_admin.

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const MODELS = ["gemini-2.5-flash", "gemini-2.0-flash", "gemini-2.0-flash-lite"];
const MAX_PROMPT_LENGTH = 2000;

const SYSTEM_PROMPT = `
Tu esi QORT sporto app UI dizaineris. Generuok TIK validų JSON (be markdown).
Stilius: profesionalus, Material 3, maxWidth 520px.
Režimai: competition (#3B82F6), training (#16C56E), blitz (#7C3AED).

JSON schema:
{
  "title": "string",
  "subtitle": "string",
  "mode": "competition|training|blitz",
  "accent_hex": "#RRGGBB",
  "image_prompt": "trumpas hero aprašymas",
  "sections": [
    {"label": "SEKCIJA", "body": "turinys", "icon_hint": "trophy|target|zap|bell|user"}
  ]
}
`;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") return jsonError("method not allowed", 405);

  const authHeader = req.headers.get("Authorization");
  if (!authHeader) return jsonError("missing authorization header", 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const geminiKey = Deno.env.get("GEMINI_API_KEY");
  if (!supabaseUrl || !anonKey || !serviceKey) {
    return jsonError("server configuration missing", 500);
  }
  if (!geminiKey) return jsonError("GEMINI_API_KEY not configured", 500);

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
  });
  const { data: { user }, error: authErr } = await userClient.auth.getUser();
  if (authErr || !user) return jsonError("unauthorized", 401);

  const supabaseAdmin = createClient(supabaseUrl, serviceKey);
  const { data: profile } = await supabaseAdmin
    .from("profiles")
    .select("is_super_admin")
    .eq("id", user.id)
    .maybeSingle();
  if (profile?.is_super_admin !== true) {
    return jsonError("Tik super administratoriams.", 403);
  }

  let prompt: string;
  try {
    const body = await req.json();
    prompt = String(body?.prompt ?? "").trim();
  } catch {
    return jsonError("invalid JSON body", 400);
  }
  if (!prompt) return jsonError("prompt required", 400);
  if (prompt.length > MAX_PROMPT_LENGTH) {
    return jsonError(`prompt per ilgas (max ${MAX_PROMPT_LENGTH})`, 400);
  }

  let lastError = "";
  for (const model of MODELS) {
    try {
      const resp = await fetch(
        `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`,
        {
          method: "POST",
          headers: {
            "x-goog-api-key": geminiKey,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            contents: [{
              role: "user",
              parts: [{ text: `${SYSTEM_PROMPT}\n\nUžklausa: ${prompt}` }],
            }],
            generationConfig: {
              temperature: 0.6,
              responseMimeType: "application/json",
            },
          }),
        },
      );

      if (!resp.ok) {
        lastError = `Gemini ${model} ${resp.status}: ${await resp.text()}`;
        console.warn(lastError);
        continue;
      }

      const data = await resp.json();
      const text: string = (data.candidates?.[0]?.content?.parts ?? [])
        .map((p: { text?: string }) => p.text ?? "")
        .join("")
        .trim();
      const spec = extractJson(text);
      if (!spec) {
        lastError = `Gemini ${model}: neteisingas JSON atsakymas`;
        continue;
      }

      return jsonOk({ spec, model });
    } catch (err) {
      lastError = `Gemini ${model}: ${String(err)}`;
      console.warn(lastError);
    }
  }

  return jsonError(friendlyError(lastError), 502);
});

function extractJson(text: string): Record<string, unknown> | null {
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch { /* bandome ištraukti */ }
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start >= 0 && end > start) {
    try {
      return JSON.parse(text.substring(start, end + 1));
    } catch { /* nepavyko */ }
  }
  return null;
}

function friendlyError(raw: string): string {
  if (raw.includes("429") || raw.toLowerCase().includes("quota")) {
    return "Viršytas Gemini API limitas. Bandykite vėliau.";
  }
  if (raw.includes("404") || raw.includes("NOT_FOUND")) {
    return "Gemini modelis nepasiekiamas serverio raktu.";
  }
  if (raw.includes("API key") || raw.includes("403")) {
    return "Serverio GEMINI_API_KEY neteisingas.";
  }
  return "Nepavyko sugeneruoti.";
}

function jsonOk(body: unknown) {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function jsonError(message: string, status: number) {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}
