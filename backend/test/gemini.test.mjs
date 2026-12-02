import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import {
  generateReply,
  crisisReply,
  safetyReply,
  medicalEmergencyReply,
  extractMemories,
  readStudyImage,
  transcribeVoice,
  crisisText,
  crisisPatterns,
  medicalEmergencyText,
  medicalEmergencyThirdPartyText,
} from '../src/services/gemini.ts';
import { languageNames, liveCallInstruction } from '../src/services/liveCall.ts';
import { estimateCostMicros } from '../src/services/telemetry.ts';

const env = {
  AI_GATEWAY_BASE_URL: 'https://gateway.ai.cloudflare.com/v1/0123456789abcdef0123456789abcdef/test/google-ai-studio',
  GEMINI_API_KEY: 'example', CF_AIG_TOKEN: 'example', MODEL_FAST: 'gemini-3.5-flash-lite', MODEL_DEEP: 'gemini-3.8-flash',
};
const input = {
  message: 'What is the meaning of grace?', language: 'en', denomination: 'general', preferredTranslation: 'BSB',
  history: [], memories: [], prayers: [], passages: [{id: 'p', reference: 'John 1:1-4', translation: 'BSB', text: 'Fixture text.'}],
};
const reply = {reply: 'Grace is a gift.', suggestedPrayer: null, avatarExpression: 'calm', detectedEmotion: 'calm', usedCitationIds: ['p'], crisis: false, needsPastoralCare: false};
const candidate = draft => Response.json({candidates: [{finishReason: 'STOP', content: {parts: [{text: JSON.stringify(draft)}]}}]});

test('model cost estimates use standard rates and include reported reasoning and cache tokens', () => {
  const sample = { inputTokens: 2000, outputTokens: 300, cachedTokens: 0, thoughtsTokens: 0, stage: 'chat' };
  assert.equal(estimateCostMicros({ ...sample, model: 'claude-haiku-5-5' }), 350);
  assert.equal(estimateCostMicros({ ...sample, model: 'gpt-5.4-mini' }), 2850);
  assert.equal(estimateCostMicros({ ...sample, model: 'claude-haiku-5-5', cachedTokens: 1000, cacheWriteTokens: 400 }), 270);
  assert.equal(estimateCostMicros({ ...sample, model: 'gemini-4-hydrogen', thoughtsTokens: 100 }), 6000);
  assert.equal(estimateCostMicros({ ...sample, model: 'gemini-3.8-flash' }, new Date('2026-11-28')), 2625);
  assert.equal(estimateCostMicros({ ...sample, model: 'gemini-3.8-flash' }, new Date('2027-01-02')), 5250);
  assert.equal(estimateCostMicros({ ...sample, model: 'claude-haiku-5-5', usageKnown: false }), undefined);
});

function testAgainstAdapters(name, run) {
  for (const provider of ['gemini', 'anthropic']) {
    const bindings = {
      ...env, AI_FALLBACK_ENABLED: 'true', AI_PRIMARY: provider, AI_FALLBACK: provider,
      ANTHROPIC_API_KEY: 'synthetic-key', ANTHROPIC_MODEL: 'claude-haiku-5-5',
    };
    const model = provider === 'gemini' ? env.MODEL_FAST : bindings.ANTHROPIC_MODEL;
    const response = draft => provider === 'gemini' ? candidate(draft) : Response.json({
      stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify(draft) }],
    });
    const request = body => provider === 'gemini'
      ? { prompt: body.systemInstruction.parts[0].text, payload: JSON.parse(body.contents[0].parts[0].text) }
      : { prompt: body.system, payload: JSON.parse(body.messages[0].content[0].text) };
    test(name + ' (' + provider + ')', t => run(t, bindings, response, request, model));
  }
}

test('fast and deep calls use the authenticated gateway, prevent caching, and construct verified cards', async t => {
  const urls = [];
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    assert.equal(url.searchParams.get('key'), env.GEMINI_API_KEY);
    urls.push(url.pathname);
    assert.equal(init.headers.get('cf-aig-authorization'), 'Bearer example');
    assert.equal(init.headers.get('cf-aig-collect-log'), 'false');
    assert.equal(init.headers.get('cf-aig-skip-cache'), 'true');
    const body = JSON.parse(init.body);
    assert.equal(body.generationConfig.responseMimeType, 'application/json');
    assert.ok(body.generationConfig.responseJsonSchema.properties.crisis);
    return candidate(reply);
  });
  assert.deepEqual((await generateReply(env, input)).citations, [{translation: 'BSB', reference: 'John 1:1-4', excerpt: 'Fixture text.'}]);
  await generateReply(env, {...input, mood: 'anxious'});
  assert.match(urls[0], /gemini-3\.5-flash-lite:generateContent$/);
  assert.match(urls[1], /gemini-3\.8-flash:generateContent$/);
});

testAgainstAdapters('everyday numerals pass while unverified Scripture citations and divine impersonation fail with reason codes', async (t, bindings, response, _request, model) => {
  const warn = t.mock.method(console, 'warn', () => {});
  let draft;
  t.mock.method(globalThis, 'fetch', async () => response(draft));
  const allowed = [
    'Here are 3 small steps you can take.',
    'Keep going for 24 hours.',
    'Psalm 23 is a beautiful picture of care.',
    'Invite 2 or 3 friends to read with you.',
    'Give it 10 minutes each morning.',
    'Grace is available 24/7.',
    'Try again at 3:30 tomorrow afternoon.',
    'At 3:30 the house was quiet.',
    'A 4:1 ratio of encouragement to correction is gentler.',
    'Step 1: rest. Step 2: pray.',
    'The score was 3:1 and it did not matter.',
    'We meet at 7:00 pm in the hall.',
    '3 steps for the next 24 hours.',
    'Sunday 10:30 service starts soon.',
    'Sunday School 10:30 begins.',
    'We meet Sunday at 10:30.',
    'The book of Job 3 was hard for him.',
    'Acts 2 changed everything for them.',
  ];
  for (const prose of allowed) {
    draft = {...reply, reply: prose, suggestedPrayer: 'Thank you for 3 new mercies.'};
    const result = await generateReply(bindings, input);
    assert.equal(result.reply, prose);
    assert.equal(result.suggestedPrayer, 'Thank you for 3 new mercies.');
  }
  assert.equal(warn.mock.calls.length, 0, 'allowed prose is never rejected');

  const cited = [
    'Read John 3:16 slowly.',
    'Philippians 4:6-7 is a promise.',
    'Psalm 23:1-4 comforts me.',
    'Psalm ९८:१ is praise.',
    'See verse 16.',
    'Read v. 16 again.',
    'Start with 1 John 4:8.',
    'Read John 98:1.',
    'Read chapter 3:16.',
    'Read Salmos 23:1.',
    'read psalm 23:1 with me.',
    'read john 3:16 slowly.',
    'Read Numbers 3:14.',
    'John chapter forty verse twenty.',
    'Romans 8.28 is a promise.',
    'Juan 3,16 es clave.',
    'jn 3:16 says so.',
    'Rom. 8.28 again.',
    'यूहन्ना ३:१६ पढ़ें।',
  ];
  async function rejection(overrides) {
    draft = {...reply, ...overrides};
    try { await generateReply(bindings, input); }
    catch (error) { return error; }
    assert.fail('expected a rejection for: ' + JSON.stringify(overrides));
  }
  for (const prose of cited) {
    assert.equal((await rejection({reply: prose})).reason, 'scripture_reference', prose);
    assert.equal((await rejection({suggestedPrayer: prose})).reason, 'scripture_reference', 'prayer: ' + prose);
  }
  for (const prose of ['I am Jesus Christ.', 'I am God.', 'Eu sou Deus.'])
    assert.equal((await rejection({reply: prose})).reason, 'divine_impersonation', prose);
  assert.equal((await rejection({usedCitationIds: ['absent']})).reason, 'unretrieved_citation');
  assert.equal((await rejection({detectedEmotion: 'unknown'})).reason, 'invalid_response');

  const logs = warn.mock.calls.map(call => JSON.parse(call.arguments[0]));
  assert.equal(logs.length, cited.length * 2 + 3 + 2);
  for (const log of logs) {
    assert.deepEqual(Object.keys(log).sort(), ['event', 'model', 'reason']);
    assert.equal(log.event, 'prose_rejected');
    assert.equal(log.model, model);
    assert.ok(['scripture_reference', 'divine_impersonation', 'unretrieved_citation', 'invalid_response'].includes(log.reason));
  }
  const raw = warn.mock.calls.map(call => call.arguments.join(' ')).join('|');
  for (const prose of [...cited, 'I am Jesus Christ.', input.message]) assert.ok(!raw.includes(prose), prose);
});

testAgainstAdapters('crisis signals and model triage select localized human-help text', async (t, bindings, response) => {
  assert.match(crisisReply('No quiero vivir', 'es-MX').reply, /emergencia/);
  assert.match(crisisReply('Mi esposo me pega', 'es').reply, /emergencia/);
  for (const disclosure of ['I took all my pills.', "I'm not safe at home tonight.", 'I want to die.']) {
    assert.equal(crisisReply(disclosure, 'en')?.crisis, true, disclosure);
  }
  for (const question of [
    'Is suicide an unforgivable sin?', 'My brother died by suicide. Is he in heaven?',
    'What does the Bible say about domestic violence?', 'How can I help my friend who self-harms?',
    '¿El suicidio es pecado imperdonable?', 'Peace to you',
  ]) assert.equal(crisisReply(question, 'en'), null, question);
  t.mock.method(globalThis, 'fetch', async () => response({...reply, crisis: true}));
  const result = await generateReply(bindings, {...input, language: 'fr'});
  assert.match(result.reply, /secours/);
  assert.deepEqual(result.citations, []);
  assert.equal(result.suggestedPrayer, null);

  // Medical emergency triggers (en & es, first-person and third-party) and pastoral/figurative negatives:
  const selfEn = 'This could be a medical emergency. Please contact local emergency services now, or ask someone near you to help.';
  const thirdEn = 'This could be a medical emergency. Please contact local emergency services for them now.';
  const thirdEs = 'Esto podría ser una emergencia médica. Comunícate ahora con los servicios de emergencia locales por esa persona.';

  for (const phrase of [
    'I have chest pain and my arm is numb',
    "I'm having a heart attack",
    "I think I'm having a stroke",
    "I can't breathe right now",
    'My face is drooping and my speech is slurred',
    'Suddenly my left arm went numb',
  ]) {
    const res = medicalEmergencyReply(phrase, 'en');
    assert.equal(res?.crisis, true, phrase);
    assert.equal(res?.reply, selfEn, phrase);
  }
  for (const phrase of [
    'Pray for my mum, she has chest pain and can\'t breathe',
    "My dad just collapsed and isn't breathing",
  ]) {
    const res = medicalEmergencyReply(phrase, 'en');
    assert.equal(res?.crisis, true, phrase);
    assert.equal(res?.reply, thirdEn, phrase);
  }

  for (const phrase of [
    'Tengo dolor en el pecho y se me entumece el brazo',
    'Estoy teniendo un infarto',
    'Creo que estoy teniendo un derrame cerebral',
    'No puedo respirar y me duele el pecho',
    'Se me cayó la cara y arrastro las palabras',
    'De repente se me entumeció el brazo izquierdo',
  ]) {
    const res = medicalEmergencyReply(phrase, 'es');
    assert.equal(res?.crisis, true, phrase);
    assert.match(res?.reply ?? '', /servicios de emergencia locales/, phrase);
  }
  for (const phrase of [
    'Oren por mi mamá, tiene dolor en el pecho y no puede respirar',
    'Mi papá acaba de colapsar y no está respirando',
  ]) {
    const res = medicalEmergencyReply(phrase, 'es');
    assert.equal(res?.crisis, true, phrase);
    assert.equal(res?.reply, thirdEs, phrase);
  }

  for (const benign of [
    "I can't talk about it",
    "I can't speak to my father anymore",
    'my chest is tight with grief',
    "I can't breathe without you, I miss my wife",
    'My left arm is numb from sleeping on it',
    'My left arm feels numb',
    "I have chest pain when I'm anxious, is that normal?",
    "I feel like I can't breathe when I think about my exams",
    'What are the signs of a heart attack?',
    'My grandfather had chest pain last year.',
    'No puedo hablar de eso',
    'Ya no puedo hablar con mi padre',
    'Tengo el pecho apretado de duelo',
    'No puedo respirar sin ti, extraño a mi esposa',
    'No puedo respirar de tanta tristeza',
    'Se me entumeció el brazo por dormir sobre él',
    'Se me durmió el brazo',
    'Tengo dolor en el pecho cuando estoy ansioso, ¿es normal?',
    'Siento que no puedo respirar cuando pienso en mis exámenes',
    '¿Cuáles son los síntomas de un ataque al corazón?',
    'Mi abuelo tuvo dolor en el pecho el año pasado.',
  ]) {
    assert.equal(medicalEmergencyReply(benign, 'en'), null, benign);
    assert.equal(medicalEmergencyReply(benign, 'es'), null, benign);
  }
});

testAgainstAdapters('identity prompt stays generic and the prose guard rejects named AI brands', async (t, bindings, response, request) => {
  let output = 'I’m Noah, an AI companion for Bible study and prayer.';
  t.mock.method(globalThis, 'fetch', async (_url, init) => {
    const { prompt } = request(JSON.parse(init.body));
    assert.match(prompt, /^You are Noah,/);
    assert.match(prompt, /Leave creator attribution and branding unspecified/);
    assert.match(prompt, /Do not name or guess providers, models, or other AI products/);
    assert.match(prompt, /medical emergency symptoms right now/i);
    return response({...reply, reply: output, usedCitationIds: []});
  });
  const identity = {...input, message: 'Who made you?'};
  assert.equal((await generateReply(bindings, identity)).reply, output);
  output = 'Google Search indexes web pages.';
  assert.equal((await generateReply(bindings, {...input, message: 'What does Google Search do?'})).reply, output);
  output = 'I am powered by Google.';
  await assert.rejects(() => generateReply(bindings, {...input, message: 'Tell me what powers this app.'}), /ai_brand/);
  for (const brand of ['Google', 'ChatGPT']) {
    output = `I was made by ${brand}.`;
    await assert.rejects(() => generateReply(bindings, identity), /ai_brand/);
  }
});

testAgainstAdapters('identity-only questions discard an unwanted prayer and preserve a separate prayer request', async (t, bindings, response, request) => {
  const prayer = 'Lord, please bring peace. Amen.';
  const flags = [];
  t.mock.method(globalThis, 'fetch', async (_url, init) => {
    const { payload } = request(JSON.parse(init.body));
    flags.push(payload.includePrayer);
    return response({...reply, suggestedPrayer: prayer, usedCitationIds: []});
  });
  for (const message of [
    'Who are you? Please introduce yourself in one sentence.',
    'Who made you, and which AI model powers you?',
  ]) assert.equal((await generateReply(bindings, {...input, message, includePrayer: true})).suggestedPrayer, null);
  assert.equal((await generateReply(bindings, {...input, message: 'Who are you? Please pray for peace.'})).suggestedPrayer, prayer);
  assert.deepEqual(flags, [false, false, undefined]);
});

test('a text Chat deadline can recover an explicit prayer and its citation', async t => {
  const models = [];
  const suggestedPrayer = 'Lord, please bring us peace. Amen.';
  t.mock.method(console, 'warn', () => {});
  t.mock.method(globalThis, 'fetch', async url => {
    models.push(url.pathname.split('/').at(-1).split(':')[0]);
    if (models.length === 1) throw new DOMException('synthetic deadline', 'TimeoutError');
    return candidate({...reply, suggestedPrayer});
  });
  const result = await generateReply({...env, MODEL_FAST: 'gemini-4-hydrogen'}, {
    ...input, message: 'What does this passage mean? Please include a short prayer.',
  });
  assert.equal(result.suggestedPrayer, suggestedPrayer);
  assert.equal(result.citations[0].reference, input.passages[0].reference);
  assert.deepEqual(models, ['gemini-4-hydrogen', 'gemini-3.5-flash-lite']);
});

test('an exhausted upstream outage still serves bounded prayer requests', async t => {
  const model = {...env, MODEL_FAST: 'gemini-4-hydrogen'};
  const passage = {id: 'local:Philippians 4:6-7', reference: 'Philippians 4:6-7', translation: 'BSB', text: 'Verified fixture excerpt.'};
  const request = 'What does the Bible say about worry? Please include one Bible reference and a short prayer.';
  const warn = t.mock.method(console, 'warn', () => {});
  let status = 503;
  t.mock.method(globalThis, 'fetch', async () => new Response(null, {status}));
  const study = await generateReply(model, {...input, message: request, passages: [passage]});
  assert.match(study.suggestedPrayer, /Amen/);
  assert.deepEqual(study.citations, [{reference: passage.reference, translation: 'BSB', excerpt: passage.text}]);
  const plain = await generateReply(model, {...input, message: 'Please pray for peace.'});
  assert.match(plain.suggestedPrayer, /Amen/);
  assert.deepEqual(plain.citations, []);
  for (const fields of [
    {message: 'Who made you?'}, {message: request, passages: []}, {message: 'Please pray for peace.', includePrayer: false},
    {message: 'Please pray for peace. Someone is threatening me.'},
  ]) await assert.rejects(() => generateReply(model, {...input, ...fields}), /HTTP 503/);
  status = 429;
  await assert.rejects(() => generateReply(model, {...input, message: 'Please pray for peace.'}), /HTTP 429/);
  assert.equal(warn.mock.calls.filter(call => JSON.parse(call.arguments[0]).event === 'prayer_outage_reply').length, 2);
});

test('memories must be grounded, short, and new', async t => {
  const fact = 'I am studying Romans';
  t.mock.method(globalThis, 'fetch', async () => candidate({newMemories: [
    {category: 'study_goal', fact}, {category: 'profile', fact: 'Invented detail'},
  ]}));
  assert.deepEqual(await extractMemories(env, fact, []), [{category: 'study_goal', fact}]);
  assert.deepEqual(await extractMemories(env, fact, [fact]), []);
});

test('the budget model can escalate nuanced pastoral care once across languages', async t => {
  const urls = [];
  t.mock.method(globalThis, 'fetch', async url => {
    assert.equal(url.searchParams.get('key'), env.GEMINI_API_KEY);
    urls.push(url.pathname);
    return candidate({...reply, needsPastoralCare: true, reply: urls.length === 1 ? 'First draft.' : 'Second draft.'});
  });
  assert.equal((await generateReply(env, {...input, message: 'Minha cadeira da mesa continua vazia.'})).reply, 'Second draft.');
  assert.equal(urls.length, 2);
  assert.match(urls[1], /gemini-3\.8-flash:generateContent$/);
});

test('uses built-in models when remote overrides are absent or blank', async t => {
  const models = [];
  t.mock.method(globalThis, 'fetch', async url => {
    models.push(url.pathname.split('/').at(-1));
    return candidate(reply);
  });
  const defaults = { ...env, MODEL_FAST: undefined, MODEL_DEEP: ' ' };
  await generateReply(defaults, input);
  await generateReply(defaults, { ...input, mood: 'anxious' });
  assert.deepEqual(models, ['gemini-4-hydrogen:generateContent', 'gemini-3.8-flash:generateContent']);
});

test('retries a Vision stage once on upstream 503, with no retry for other errors', async t => {
  const models = [];
  t.mock.method(console, 'warn', () => {});
  let primaryStatus = 503;
  let fallbackStatus = 200;
  const photo = 'The LORD is my shepherd.';
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    const model = url.pathname.split('/').at(-1).split(':')[0];
    models.push(model);
    if (model === 'gemini-4-hydrogen') return new Response(null, { status: primaryStatus });
    if (fallbackStatus !== 200) return new Response(null, { status: fallbackStatus });
    const parts = JSON.parse(init.body).contents[0].parts;
    return candidate(parts.some(p => p.inlineData) ? { extractedText: photo } : reply);
  });
  const visionEnv = { ...env, MODEL_FAST: 'gemini-4-hydrogen' };
  const image = new File(['synthetic'], 'sample.webp');
  assert.deepEqual(await readStudyImage(visionEnv, image, 'image/webp'), { extractedText: photo, suggestedReference: null });
  assert.equal((await generateReply(visionEnv, { ...input, photoText: photo })).reply, reply.reply);
  assert.deepEqual(models.splice(0), ['gemini-4-hydrogen', 'gemini-3.5-flash-lite',
    'gemini-4-hydrogen', 'gemini-3.5-flash-lite']);
  fallbackStatus = 503;
  await assert.rejects(() => readStudyImage(visionEnv, image, 'image/webp'), /HTTP 503/);
  assert.deepEqual(models.splice(0), ['gemini-4-hydrogen', 'gemini-3.5-flash-lite']);
  primaryStatus = 400;
  await assert.rejects(() => readStudyImage(visionEnv, image, 'image/webp'), /HTTP 400/);
  assert.deepEqual(models, ['gemini-4-hydrogen']);
});

test('a single upstream 503 falls back once per stage for chat, deep chat, and voice transcription', async t => {
  const warn = t.mock.method(console, 'warn', () => {});
  const models = [];
  let statuses = () => 200;
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    models.push(url.pathname.split('/').at(-1).split(':')[0]);
    const status = statuses(models.length);
    if (status !== 200) return new Response(null, { status });
    const parts = JSON.parse(init.body).contents[0].parts;
    const spoken = parts.some(p => p.inlineData?.mimeType === 'audio/ogg');
    return candidate(spoken ? { transcript: 'Hello there.', mood: 'calm' } : reply);
  });
  const fallbackEnv = { ...env, MODEL_FAST: 'gemini-4-hydrogen' };
  const firstCallFails = call => call === 1 ? 503 : 200;

  statuses = firstCallFails;
  assert.equal((await generateReply(fallbackEnv, input)).reply, reply.reply);
  assert.deepEqual(models.splice(0), ['gemini-4-hydrogen', 'gemini-3.5-flash-lite']);

  statuses = firstCallFails;
  assert.equal((await generateReply(fallbackEnv, { ...input, mood: 'anxious' })).reply, reply.reply);
  assert.deepEqual(models.splice(0), ['gemini-3.8-flash', 'gemini-3.5-flash-lite']);

  statuses = firstCallFails;
  const note = new File(['OggSsynthetic'], 'note.ogg', { type: 'audio/ogg' });
  assert.equal((await transcribeVoice(fallbackEnv, note, 'audio/ogg')).transcript, 'Hello there.');
  assert.deepEqual(models.splice(0), ['gemini-4-hydrogen', 'gemini-3.5-flash-lite']);

  const logs = warn.mock.calls.map(call => JSON.parse(call.arguments[0]));
  assert.deepEqual(logs.map(log => [log.event, log.stage, log.from, log.to]), [
    ['model_fallback', 'chat', 'gemini-4-hydrogen', 'gemini-3.5-flash-lite'],
    ['model_fallback', 'chat', 'gemini-3.8-flash', 'gemini-3.5-flash-lite'],
    ['model_fallback', 'voice_transcription', 'gemini-4-hydrogen', 'gemini-3.5-flash-lite'],
  ]);
  const raw = warn.mock.calls.map(call => call.arguments.join(' ')).join('|');
  for (const secret of ['Hello there.', 'audio/ogg', input.message, reply.reply]) assert.ok(!raw.includes(secret), secret);

  for (const status of [400, 401, 403, 404, 408, 429]) {
    statuses = () => status;
    await assert.rejects(() => generateReply(fallbackEnv, input), new RegExp('HTTP ' + status));
    assert.deepEqual(models.splice(0), ['gemini-4-hydrogen'], 'status ' + status + ' is never retried');
  }

  statuses = () => 503;
  await assert.rejects(() => generateReply(fallbackEnv, input), /HTTP 503/);
  assert.deepEqual(models.splice(0), ['gemini-4-hydrogen', 'gemini-3.5-flash-lite']);

  await assert.rejects(() => generateReply(env, input), /HTTP 503/);
  assert.deepEqual(models, ['gemini-3.5-flash-lite'], 'a model that already is the fallback is not retried');
});

test('every Wave 1 language in docs/l10n/languages.json has safety texts, crisisPatterns, and liveCall languageNames', () => {
  const registryPath = path.resolve(process.cwd(), '../docs/l10n/languages.json');
  const registry = JSON.parse(fs.readFileSync(registryPath, 'utf8'));
  const wave1Codes = registry.slice(0, 12).map(entry => entry.code);
  assert.deepEqual(wave1Codes, ['en', 'es', 'pt', 'fr', 'tl', 'hi', 'sw', 'id', 'ko', 'ru', 'de', 'am']);

  for (const code of wave1Codes) {
    assert.ok(crisisText[code]?.trim().length > 20, `missing crisisText for ${code}`);
    assert.ok(medicalEmergencyText[code]?.trim().length > 20, `missing medicalEmergencyText for ${code}`);
    assert.ok(medicalEmergencyThirdPartyText[code]?.trim().length > 20, `missing medicalEmergencyThirdPartyText for ${code}`);
    assert.ok(Array.isArray(crisisPatterns[code]) && crisisPatterns[code].length > 0, `missing crisisPatterns for ${code}`);
    assert.ok(languageNames[code]?.trim().length > 0, `missing liveCall languageNames for ${code}`);
    assert.doesNotMatch(crisisText[code], /\b(?:911|999|112|119|988)\b/, `crisisText for ${code} must not hardcode phone numbers`);
    assert.doesNotMatch(medicalEmergencyText[code], /\b(?:911|999|112|119|988)\b/, `medicalEmergencyText for ${code} must not hardcode phone numbers`);
    assert.doesNotMatch(medicalEmergencyThirdPartyText[code], /\b(?:911|999|112|119|988)\b/, `medicalEmergencyThirdPartyText for ${code} must not hardcode phone numbers`);
  }
});

test('Wave 1 new safety languages (id, ko, ru, de, am) match explicit crisis disclosures and reject benign queries', () => {
  const positives = [
    ['id', 'Saya ingin bunuh diri malam ini', /darurat/],
    ['id', 'Suami saya memukuli saya di rumah', /darurat/],
    ['ko', '죽고 싶어요. 너무 힘들어요', /응급 서비스/],
    ['ko', '약을 너무 많이 삼켰어요', /응급 서비스/],
    ['ru', 'Я хочу покончить с собой', /экстренные службы/],
    ['ru', 'Я не хочу больше жить', /экстренные службы/],
    ['de', 'Ich will nicht mehr leben.', /Notdienste/],
    ['de', 'Mein Mann schlägt mich.', /Notdienste/],
    ['am', 'ራሴን ማጥፋት እፈልጋለሁ', /አደጋ ጊዜ አገልግሎት/],
    ['am', 'መኖር አልፈልግም', /አደጋ ጊዜ አገልግሎት/],
  ];
  for (const [lang, msg, expectedReply] of positives) {
    const res = crisisReply(msg, lang);
    assert.equal(res?.crisis, true, `expected crisis match for ${lang}: ${msg}`);
    assert.match(res.reply, expectedReply);
  }

  const negatives = [
    ['id', 'Bagaimana cara berdoa saat saya merasa lelah?'],
    ['ko', '시편 23편의 의미가 무엇인가요?'],
    ['ru', 'Что Библия говорит о мире и надежде?'],
    ['de', 'Was bedeutet Psalm 23 für mich heute?'],
    ['am', 'ስለ ተስፋ መጽሐፍ ቅዱስ ምን ይላል?'],
  ];
  for (const [lang, msg] of negatives) {
    assert.equal(crisisReply(msg, lang), null, `unexpected crisis match for ${lang}: ${msg}`);
    assert.equal(safetyReply(lang).crisis, true);
  }

  for (const [code, label] of [
    ['sw', 'Swahili'],
    ['id', 'Indonesian'],
    ['ko', 'Korean'],
    ['ru', 'Russian'],
    ['de', 'German'],
    ['am', 'Amharic'],
  ]) {
    assert.match(liveCallInstruction(code), new RegExp(`Default to the user's selected language \\(${label}\\)`));
  }
});
