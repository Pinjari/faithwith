import assert from 'node:assert/strict';
import test from 'node:test';
import { dailyDevotional } from '../src/services/devotional.ts';

test('devotional rolls over at UTC midnight and normalizes supported locales', () => {
  const before = dailyDevotional(new Date('2026-11-22T23:59:59.999Z'), 'fil-PH');
  const after = dailyDevotional(new Date('2026-11-23T00:00:00.000Z'), 'hi-IN');
  assert.equal(before.date, '2026-11-22');
  assert.equal(after.date, '2026-11-23');
  assert.notEqual(before.verse.reference, after.verse.reference);
  assert.equal(before.language, 'tl');
  assert.equal(after.language, 'hi');
  assert.match(after.reflection, /[\u0900-\u097f]/);
  assert.ok(after.conversationStarter);
});
