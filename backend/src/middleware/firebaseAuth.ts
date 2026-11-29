import type { MiddlewareHandler } from 'hono';
import type { AppEnv } from '../index';

const jwksUrl = 'https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com';
const rsa = { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' };
const encoder = new TextEncoder();
const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: false });
let cache = { keys: new Map<string, CryptoKey>(), expires: 0, refreshed: 0 };
let retryAfter = 0;

class KeysUnavailable extends Error {}

async function signingKey(kid: string) {
  const now = Date.now();
  const fresh = cache.expires > now;
  const cachedKey = fresh ? cache.keys.get(kid) : undefined;
  if (cachedKey) return cachedKey;
  if (now < retryAfter) throw new KeysUnavailable();
  // Bound refreshes from arbitrary kids while allowing newly rotated keys.
  if (fresh && now - cache.refreshed < 30_000) return;
  cache.refreshed = now;

  try {
    const response = await fetch(jwksUrl, { signal: AbortSignal.timeout(4000), redirect: 'manual' });
    if (!response.ok) throw new KeysUnavailable();
    const jwks = await response.json<{ keys: (JsonWebKey & { kid?: string })[] }>();
    const keys = new Map<string, CryptoKey>();
    for (const jwk of jwks.keys) {
      if (jwk.kty === 'RSA' && jwk.alg === 'RS256' && jwk.use === 'sig' && typeof jwk.kid === 'string') {
        keys.set(jwk.kid, await crypto.subtle.importKey('jwk', jwk, rsa, false, ['verify']));
      }
    }
    if (keys.size === 0) throw new KeysUnavailable();
    const maxAge = Number(/\bmax-age=(\d+)/i.exec(response.headers.get('cache-control') ?? '')?.[1] ?? 0);
    const age = Number(response.headers.get('age') ?? 0);
    cache = { keys, refreshed: now, expires: now + Math.max(0, maxAge - age) * 1000 };
    return keys.get(kid);
  } catch {
    retryAfter = now + 5000;
    throw new KeysUnavailable();
  }
}

function decode(segment: string) {
  return Uint8Array.from(atob(segment.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
}

async function verifiedUid(authorization: string, project: string) {
  if (authorization.length > 16_384) return;
  const token = /^Bearer ([\w-]+)\.([\w-]+)\.([\w-]+)$/i.exec(authorization);
  if (!token) return;
  const [, header, payload, signature] = token;
  const h = JSON.parse(decoder.decode(decode(header)));
  if (h?.alg !== 'RS256' || typeof h.kid !== 'string' || !h.kid || h.kid.length > 128 || h.crit !== undefined) return;
  const p = JSON.parse(decoder.decode(decode(payload)));
  const now = Math.floor(Date.now() / 1000);
  if (p?.aud !== project || p.iss !== 'https://securetoken.google.com/' + project ||
      typeof p.sub !== 'string' || !p.sub || p.sub.length > 128 ||
      !Number.isSafeInteger(p.exp) || p.exp <= now ||
      !Number.isSafeInteger(p.iat) || p.iat <= 0 || p.iat > now ||
      !Number.isSafeInteger(p.auth_time) || p.auth_time <= 0 || p.auth_time > now ||
      (p.nbf !== undefined && (!Number.isSafeInteger(p.nbf) || p.nbf > now))) return;

  const key = await signingKey(h.kid);
  if (key && await crypto.subtle.verify(rsa, key, decode(signature), encoder.encode(header + '.' + payload))) {
    return { uid: p.sub as string, signedInWithPassword: p.firebase?.sign_in_provider === 'password' };
  }
}

export const firebaseAuth: MiddlewareHandler<AppEnv> = async (c, next) => {
  if (!c.env.FIREBASE_PROJECT_ID) return c.json({ error: 'Authentication unavailable' }, 503);
  let identity: Awaited<ReturnType<typeof verifiedUid>>;
  try {
    identity = await verifiedUid(c.req.header('Authorization') ?? '', c.env.FIREBASE_PROJECT_ID);
  } catch (error) {
    if (error instanceof KeysUnavailable) return c.json({ error: 'Authentication unavailable' }, 503);
    // Malformed encodings, JSON or signatures are invalid credentials.
  }
  if (!identity) {
    c.header('WWW-Authenticate', 'Bearer');
    return c.json({ error: 'Unauthorized' }, 401);
  }
  c.set('uid', identity.uid);
  c.set('signedInWithPassword', identity.signedInWithPassword);
  await next();
};
