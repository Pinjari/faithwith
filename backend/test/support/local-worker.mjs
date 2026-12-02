import { generateKeyPairSync, sign } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';

// Apply every migration in order so tests run against the real schema.
function migrate(sqlite) {
  const dir = new URL('../../migrations/', import.meta.url);
  for (const file of readdirSync(dir).filter(name => name.endsWith('.sql')).sort())
    sqlite.exec(readFileSync(new URL(file, dir), 'utf8'));
}

// Run the Worker's D1 statements against the starter migration, including batch rollback.
function localD1(sqlite) {
  function prepare(sql, args = []) {
    const statement = sqlite.prepare(sql);
    const execute = () => ({
      results: statement.all(...args),
      success: true,
      meta: { changes: sqlite.prepare('SELECT changes() AS n').get().n },
    });
    return {
      bind: (...values) => prepare(sql, values),
      first: async (column) => {
        const row = statement.get(...args);
        return (column ? row?.[column] : row) ?? null;
      },
      all: async () => execute(),
      run: async () => execute(),
      execute,
    };
  }
  return {
    prepare,
    async batch(statements) {
      sqlite.exec('BEGIN');
      try {
        const results = statements.map(s => s.execute());
        sqlite.exec('COMMIT');
        return results;
      } catch (error) {
        sqlite.exec('ROLLBACK');
        throw error;
      }
    },
  };
}

// The auth middleware caches the JWKS by `kid` for the life of the process, so every test in this file
// signs with one shared key instead of minting a new pair per test.
const localKeys = generateKeyPairSync('rsa', { modulusLength: 2048 });
const localJwk = { ...localKeys.publicKey.export({ format: 'jwk' }), kid: 'local', use: 'sig', alg: 'RS256' };
function localCredentials(uid, project) {
  const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const payload = { sub: uid, iss: 'https://securetoken.google.com/' + project, aud: project, auth_time: now, iat: now, exp: now + 3600 };
  const data = b64({ alg: 'RS256', kid: 'local' }) + '.' + b64(payload);
  return 'Bearer ' + data + '.' + sign('RSA-SHA256', Buffer.from(data), localKeys.privateKey).toString('base64url');
}

export { migrate, localD1, localCredentials, localJwk };
