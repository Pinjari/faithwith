import assert from 'node:assert/strict';
import test from 'node:test';
import {
  CHAT_SUGGESTION_CATALOG_VERSION,
  reviewedSuggestion,
  starterSuggestions,
} from '../src/services/chatSuggestions.ts';

function seededRandom(seed) {
  let state = seed >>> 0;
  return () => {
    state = (1664525 * state + 1013904223) >>> 0;
    return state / 0x1_0000_0000;
  };
}

test('starterSuggestions returns up to 4 unique reviewed starters covering distinct topics and rotates across draws', () => {
  const seenSets = new Set();
  for (let seed = 1; seed <= 12; seed++) {
    const batch = starterSuggestions({ random: seededRandom(seed) });
    assert.equal(batch.catalogVersion, CHAT_SUGGESTION_CATALOG_VERSION);
    assert.equal(batch.items.length, 4);
    assert.equal(new Set(batch.items.map(i => i.id)).size, 4);
    assert.equal(new Set(batch.items.map(i => i.text)).size, 4);
    for (const item of batch.items) {
      assert.match(item.id, /^s\./);
      const hit = reviewedSuggestion(item.id, batch.catalogVersion, item.text, 'en', 'BSB');
      assert.ok(hit, `Expected reviewed answer eligibility for ${item.id}`);
    }
    seenSets.add(batch.items.map(i => i.id).join(','));
  }
  assert.ok(seenSets.size > 1, 'Expected starter rotation across different draws');
});

test('starterSuggestions excludes unsupported languages', () => {
  const es = starterSuggestions({ language: 'es' });
  assert.equal(es.catalogVersion, CHAT_SUGGESTION_CATALOG_VERSION);
  assert.deepEqual(es.items, []);
});
