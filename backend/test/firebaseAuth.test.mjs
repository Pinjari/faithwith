import assert from 'node:assert/strict';
import test from 'node:test';
import { firebaseAuth } from '../src/middleware/firebaseAuth.ts';

test('requires Firebase project claims and a signature from cached Google keys', async (t) => {
  const algorithm = { name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' };
  const pair = await crypto.subtle.generateKey(algorithm, true, ['sign', 'verify']);
  const jwk = { ...await crypto.subtle.exportKey('jwk', pair.publicKey), alg: 'RS256', kid: 'test', use: 'sig' };
  const epoch = Date.now();
  let time = epoch;
  t.mock.method(Date, 'now', () => time);
  let available = true;
  let currentKey = jwk;
  const lookup = t.mock.method(globalThis, 'fetch', async (url) => {
    assert.equal(url, 'https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com');
    if (!available) return new Response(null, { status: 503 });
    return Response.json({ keys: [currentKey] }, { headers: { 'Cache-Control': 'public, max-age=90' } });
  });
  const now = Math.floor(epoch / 1000);
  const claims = { sub: 'sample-user', aud: 'test-project', iss: 'https://securetoken.google.com/test-project', iat: now, exp: now + 3600, auth_time: now - 60 };
  const encode = o => Buffer.from(JSON.stringify(o)).toString('base64url');
  async function token(extra = {}, alg = 'RS256', kid = 'test') {
    const data = encode({ alg, kid }) + '.' + encode({ ...claims, ...extra });
    const signature = await crypto.subtle.sign(algorithm, pair.privateKey, Buffer.from(data));
    return data + '.' + Buffer.from(signature).toString('base64url');
  }
  async function request(credential) {
    let status = 0, uid;
    await firebaseAuth({
      env: { FIREBASE_PROJECT_ID: 'test-project' },
      req: { header: () => credential ? 'Bearer ' + credential : undefined },
      set: (key, value) => {
        if (key === 'uid') uid = value;
        else {
          assert.equal(key, 'signedInWithPassword');
          assert.equal(value, false);
        }
      },
      header() {},
      json: (_, code) => { status = code; }
    }, () => { status = 200; });
    return [status, uid];
  }
  const valid = await token();
  assert.deepEqual(await request(valid), [200, claims.sub]);
  assert.deepEqual(await request(valid), [200, claims.sub]);
  for (const extra of [{ aud: 'wrong' }, { iss: 'wrong' }, { sub: '' }, { exp: now }, { iat: now + 5 }, { auth_time: now + 5 }, { nbf: now + 5 }]) {
    assert.deepEqual(await request(await token(extra)), [401, undefined]);
  }
  assert.deepEqual(await request(await token({}, 'HS256')), [401, undefined]);
  assert.deepEqual(await request(await token({}, 'RS256', 'new')), [401, undefined]);
  assert.deepEqual(await request(valid.split('.').slice(0, 2).join('.') + '.YQ'), [401, undefined]);
  assert.deepEqual(await request(null), [401, undefined]);
  assert.equal(lookup.mock.callCount(), 1);

  time += 31_000;
  currentKey = { ...jwk, kid: 'new' };
  const rotated = await token({}, 'RS256', 'new');
  assert.deepEqual(await request(rotated), [200, claims.sub]);
  assert.equal(lookup.mock.callCount(), 2);

  time += 91_000;
  available = false;
  assert.deepEqual(await request(rotated), [503, undefined]);
  assert.deepEqual(await request(rotated), [503, undefined]);
  assert.equal(lookup.mock.callCount(), 3);
});
