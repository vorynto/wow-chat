import "jsr:@supabase/functions-js/edge-runtime.d.ts";

// Builds an Open Graph link preview server-side so the browser (blocked by CORS) can embed it in
// the E2E message. Same privacy model as the mobile app: the SENDER's backend fetches the page,
// the recipient only ever reads the embedded payload and never touches the target site.
// JWT-gated (only signed-in users) and SSRF-guarded (no private / internal hosts).

const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const UA =
  "Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile";

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

function isBlockedHost(hostRaw: string): boolean {
  const h = hostRaw.toLowerCase();
  if (!h) return true;
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".internal") || h.endsWith(".local")) return true;
  if (h === "metadata.google.internal") return true;
  if (h === "[::1]" || h.startsWith("[fc") || h.startsWith("[fd") || h.startsWith("[fe80")) return true;
  const m = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (m) {
    const a = +m[1], b = +m[2];
    if (a === 0 || a === 10 || a === 127) return true;
    if (a === 169 && b === 254) return true; // link-local / cloud metadata
    if (a === 192 && b === 168) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT
    if (a >= 224) return true; // multicast / reserved
  }
  return false;
}

function meta(html: string, prop: string): string | null {
  const esc = prop.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  let m = html.match(new RegExp(`<meta[^>]+(?:property|name)=["']${esc}["'][^>]+content=["']([^"']*)["']`, "i"));
  if (m) return m[1];
  m = html.match(new RegExp(`<meta[^>]+content=["']([^"']*)["'][^>]+(?:property|name)=["']${esc}["']`, "i"));
  return m ? m[1] : null;
}

function decodeEntities(s: string | null): string | null {
  if (s == null) return null;
  return s.replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#39;/g, "'")
    .replace(/&apos;/g, "'").replace(/&lt;/g, "<").replace(/&gt;/g, ">").trim();
}

async function timed<T>(fn: (signal: AbortSignal) => Promise<T>, ms: number): Promise<T> {
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), ms);
  try { return await fn(ctl.signal); } finally { clearTimeout(t); }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "method" }, 405);

  let url = "";
  try { url = ((await req.json())?.url ?? "").toString(); } catch { /* ignore */ }
  let uri: URL;
  try { uri = new URL(url); } catch { return json({ error: "bad url" }, 400); }
  if (uri.protocol !== "http:" && uri.protocol !== "https:") return json({ error: "scheme" }, 400);
  if (isBlockedHost(uri.hostname)) return json({ error: "host" }, 400);

  try {
    const resp = await timed((signal) => fetch(uri.toString(), {
      headers: { "User-Agent": UA, "Accept": "text/html,application/xhtml+xml" },
      redirect: "follow", signal,
    }), 5000);
    if (!resp.ok) return json({ error: "status" });
    const ctype = resp.headers.get("content-type") || "";
    if (!ctype.includes("html")) return json({ error: "not html" });
    const html = (await resp.text()).slice(0, 600000);

    const title = decodeEntities(
      meta(html, "og:title") ?? meta(html, "twitter:title") ??
      (html.match(/<title[^>]*>([^<]*)<\/title>/i)?.[1] ?? null));
    const desc = decodeEntities(
      meta(html, "og:description") ?? meta(html, "twitter:description") ?? meta(html, "description"));
    const rawImg = meta(html, "og:image") ?? meta(html, "twitter:image") ?? meta(html, "og:image:url");
    let imageUrl: string | null = null;
    if (rawImg) { try { imageUrl = new URL(rawImg, uri).toString(); } catch { imageUrl = null; } }

    let img: string | null = null;
    if (imageUrl) {
      try {
        const iu = new URL(imageUrl);
        if ((iu.protocol === "http:" || iu.protocol === "https:") && !isBlockedHost(iu.hostname)) {
          const ir = await timed((signal) => fetch(iu.toString(), {
            headers: { "User-Agent": UA, "Accept": "image/*", "Referer": uri.toString() },
            redirect: "follow", signal,
          }), 6000);
          if (ir.ok) {
            const buf = new Uint8Array(await ir.arrayBuffer());
            if (buf.length > 0 && buf.length <= 200000) {
              let bin = "";
              for (let i = 0; i < buf.length; i++) bin += String.fromCharCode(buf[i]);
              img = btoa(bin);
            }
          }
        }
      } catch { /* image best-effort */ }
    }

    if (!title && !desc && !img && !imageUrl) return json({ error: "empty" });
    const out: Record<string, string> = { url };
    if (title) out.t = title.slice(0, 200);
    if (desc) out.d = desc.slice(0, 400);
    if (img) out.img = img;
    else if (imageUrl) out.iu = imageUrl;
    return json(out);
  } catch (_e) {
    return json({ error: "fetch" });
  }
});
