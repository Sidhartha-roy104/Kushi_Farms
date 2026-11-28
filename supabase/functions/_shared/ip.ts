/**
 * Extracts the client IP from trusted edge/proxy headers on Supabase Edge Functions.
 * Priority:
 *  1. `cf-connecting-ip` — set by Cloudflare at the edge (overwrites client-supplied values)
 *  2. `x-real-ip` — set by Supabase/Envoy reverse proxy
 *  3. Rightmost entry of `x-forwarded-for` — appended by the trusted proxy (client can only prepend left)
 */
export function getClientIp(req: Request): string {
  const cfIp = req.headers.get('cf-connecting-ip')?.trim();
  if (cfIp) return cfIp;

  const realIp = req.headers.get('x-real-ip')?.trim();
  if (realIp) return realIp;

  const xff = req.headers.get('x-forwarded-for');
  if (xff) {
    const parts = xff.split(',').map((s) => s.trim()).filter(Boolean);
    if (parts.length > 0) return parts[parts.length - 1];
  }

  return 'unknown';
}
