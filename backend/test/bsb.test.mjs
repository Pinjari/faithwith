import assert from 'node:assert/strict';
import test from 'node:test';
import { bsbEdition, passageCandidates, resolvePassage } from '../src/services/bsb.ts';

// Expected wording is copied from the pinned publisher release (bereanbible.com/bsb.txt,
// Last-Modified 2026-07-31, SHA-256 in `bsbEdition`) and is deliberately independent of the seed,
// so a fresh paraphrase in `bsb.ts` fails this test instead of passing against itself.
const publishedIsaiah4110 = 'Do not fear, for I am with you; do not be afraid, for I am your God. ' +
  'I will strengthen you; I will surely help you; I will uphold you with My righteous right hand.';

test('the seed records the publisher edition it was compared against', () => {
  assert.equal(bsbEdition.abbreviation, 'BSB');
  assert.equal(bsbEdition.file, 'https://bereanbible.com/bsb.txt');
  assert.equal(bsbEdition.lastModified, '2026-07-31T14:02:14Z');
  assert.equal(bsbEdition.bytes, 4331393);
  assert.match(bsbEdition.sha256, /^[0-9a-f]{64}$/);
});

test('Isaiah 41:10 resolves to the exact published BSB wording', () => {
  const isaiah = resolvePassage('Isaiah 41:10');
  assert.equal(isaiah.verified, true);
  assert.equal(isaiah.reference, 'Isaiah 41:10');
  assert.deepEqual(isaiah.verses, [{ verse: 10, text: publishedIsaiah4110 }]);
  assert.equal(isaiah.text, publishedIsaiah4110);
  assert.equal(resolvePassage('isa 41:10').text, publishedIsaiah4110);
  assert.equal(resolvePassage('Isaiah 41:10').translation, 'BSB');
  // The earlier paraphrase must not come back.
  assert.ok(!isaiah.text.includes('dismayed'));
  assert.ok(!isaiah.text.includes('and help you'));
});

test('resolves a confirmed reference to exact local BSB text', () => {
  const verse = resolvePassage('Psalm 23:1');
  assert.equal(verse.verified, true);
  assert.equal(verse.translation, 'BSB');
  assert.equal(verse.source, 'Berean Standard Bible (BSB)');
  assert.equal(verse.reference, 'Psalm 23:1');
  assert.equal(verse.text, 'The LORD is my shepherd; I shall not want.');
  assert.deepEqual(verse.verses, [{ verse: 1, text: 'The LORD is my shepherd; I shall not want.' }]);

  const range = resolvePassage('psalms 23:1-3');
  assert.equal(range.verified, true);
  assert.equal(range.reference, 'Psalm 23:1-3');
  assert.deepEqual(range.verses.map(v => v.verse), [1, 2, 3]);
  assert.match(range.text, /The LORD is my shepherd.*quiet waters\./);
  assert.match(range.text, /for the sake of His name\.$/);

  assert.equal(resolvePassage('Salmo 23:1').reference, 'Psalm 23:1');
  assert.equal(resolvePassage('ps 23:1').reference, 'Psalm 23:1');
  assert.equal(resolvePassage('Jn 3:16').reference, 'John 3:16');
  assert.equal(resolvePassage('यूहन्ना 3:16').reference, 'John 3:16');

  // A fully available range resolves every verse; one missing verse makes the whole range unverified.
  const fullChapter = resolvePassage('Psalm 23:1-6');
  assert.equal(fullChapter.verified, true);
  assert.deepEqual(fullChapter.verses.map(v => v.verse), [1, 2, 3, 4, 5, 6]);
  assert.equal(fullChapter.text, fullChapter.verses.map(v => v.text).join(' '));
});

test('refuses to render a passage that is not fully present in the local source', () => {
  assert.deepEqual(resolvePassage('Hezekiah 3:1'), {
    verified: false, reference: 'Hezekiah 3:1', reason: 'unknown_book',
  });
  assert.deepEqual(resolvePassage('Psalm 23:9'), {
    verified: false, reference: 'Psalm 23:9', reason: 'not_in_local_source',
  });
  assert.deepEqual(resolvePassage('Psalm 23:1-9'), {
    verified: false, reference: 'Psalm 23:1-9', reason: 'not_in_local_source',
  });
  assert.equal(resolvePassage('Psalm 23').reason, 'invalid_reference');
  assert.equal(resolvePassage('Psalm 23:5-2').reason, 'invalid_reference');
  assert.equal(resolvePassage('Psalm 23:1-90').reason, 'invalid_reference');
  assert.equal(resolvePassage('').verified, false);
});

test('OCR and model references become de-duplicated candidates, never verified text', () => {
  const candidates = passageCandidates(
    'The LORD is my shepherd. Psalm 23:1-3. Read also John 3:16.',
    'Psalm 23:1',
  );
  assert.deepEqual(candidates, ['Psalm 23:1', 'Psalm 23:1-3', 'John 3:16']);
  assert.deepEqual(passageCandidates('No reference here.'), []);
  assert.deepEqual(passageCandidates('Unknown 3:16 and Psalm 23:1'), ['Psalm 23:1']);
  assert.deepEqual(passageCandidates('Psalm 23', 'Psalm 23:1'), ['Psalm 23:1']);
});
