// DV Home Physio — Cloudflare Worker
// Serves the app (static files) and a small private API for large patient reports in Cloudflare R2.
// Every R2 request must carry a valid DV sign-in (Supabase access token) of a DV member.

const json = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' } });

async function isMember(req, env) {
  const auth = req.headers.get('authorization') || '';
  if (!/^Bearer\s+\S+/.test(auth)) return false;
  const r = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/dv_is_member`, {
    method: 'POST',
    headers: { apikey: env.SUPABASE_KEY, authorization: auth, 'content-type': 'application/json' },
    body: '{}'
  });
  if (!r.ok) return false;
  return (await r.json()) === true;
}

const safeKey = k => /^[A-Za-z0-9._\-\/]{3,300}$/.test(k) && !k.includes('..');

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (!url.pathname.startsWith('/api/r2')) return env.ASSETS.fetch(req);

    if (url.pathname === '/api/r2/ping') return json({ r2: !!env.R2 });
    if (!env.R2) return json({ error: 'R2 storage is not connected yet' }, 503);
    if (!(await isMember(req, env))) return json({ error: 'Not allowed' }, 401);

    const key = decodeURIComponent(url.pathname.slice('/api/r2/'.length));
    if (!safeKey(key)) return json({ error: 'Bad file name' }, 400);

    if (req.method === 'PUT') {
      const type = req.headers.get('content-type') || 'application/octet-stream';
      if (!/^(image\/|application\/pdf$|video\/)/.test(type)) return json({ error: 'Only images, PDFs or videos' }, 415);
      const obj = await env.R2.put(key, req.body, { httpMetadata: { contentType: type } });
      return json({ ok: true, size: obj.size });
    }
    if (req.method === 'GET') {
      const obj = await env.R2.get(key);
      if (!obj) return json({ error: 'Not found' }, 404);
      const h = new Headers();
      obj.writeHttpMetadata(h);
      h.set('cache-control', 'private, no-store');
      return new Response(obj.body, { headers: h });
    }
    if (req.method === 'DELETE') {
      await env.R2.delete(key);
      return json({ ok: true });
    }
    return json({ error: 'Method not allowed' }, 405);
  }
};
