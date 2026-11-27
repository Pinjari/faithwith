import { resolvePassage } from './bsb';

export const CHAT_SUGGESTION_CATALOG_VERSION = '2026-11-24.1';

export type StarterTopic = 'prayer' | 'scripture' | 'faith' | 'everyday';
type CatalogEntry = [
  question: string,
  reply: string,
  reference?: string,
  starter?: { topic: StarterTopic; weight: number },
];

export type StarterSuggestionItem = { id: string; text: string };
export type StarterSuggestionsPayload = { catalogVersion: string; items: StarterSuggestionItem[] };

const catalog = new Map<string, CatalogEntry>([
  ['s.prayer.how-to-start.v1', ['How do I start praying when I don’t know what to say?', 'Start with one honest sentence. Name something you’re thankful for, something that weighs on you, or something you need help with. A prayer can be brief and still be sincere.', undefined, { topic: 'prayer', weight: 1.3 }]],
  ['s.bible.where-to-begin.v1', ['Where should I begin reading the Bible?', 'Start with Mark for a short introduction to Jesus’ life and teaching. Read one scene at a time and ask what it shows about Jesus and how people respond.', undefined, { topic: 'scripture', weight: 1.3 }]],
  ['s.anxiety.verses.v1', ['What does the Bible say about worry and anxiety?', 'Paul invites believers to bring their concerns to God in prayer and thanksgiving. Start by naming one worry. Feeling anxious can coexist with faith, and seeking support can be part of caring for yourself.', 'Philippians 4:6-7', { topic: 'everyday', weight: 1.2 }]],
  ['s.psalm23.meaning.v1', ['What does Psalm 23 mean?', 'Psalm 23 pictures God as a shepherd who guides and sustains, then as a host who welcomes. The dark valley is part of the journey. The reassurance is that the speaker is accompanied through it.', 'Psalm 23:1-4', { topic: 'scripture', weight: 1.0 }]],
  ['s.grace.meaning.v1', ['What is grace, in simple words?', 'Grace is God’s freely given favor and help. Christians use the word for the mercy they receive through Jesus and the help God gives them to grow. Think of a gift you receive before you could earn it.', undefined, { topic: 'faith', weight: 1.1 }]],
  ['s.gratitude.practice.v1', ['How can I practice gratitude this week?', 'At the end of each day, name one concrete thing you appreciated and why. Write it down, thank the person involved, or bring it into prayer.', undefined, { topic: 'everyday', weight: 1.0 }]],
  ['f.prayer.lords-prayer.v1', ['What is the Lord’s Prayer?', 'The Lord’s Prayer is how Jesus teaches his disciples to pray. It honors God and asks for his will to be done, then asks for daily needs, forgiveness, and protection.']],
  ['f.prayer.daily-habit.v1', ['How can I make prayer a daily habit?', 'Pick a moment you already repeat, such as pouring a morning drink. Use it for a short prayer with one word of thanks and one concern.']],
  ['f.bible.reading-plan.v1', ['Can you suggest a simple reading plan?', 'Try one chapter of Mark a day for sixteen days. After reading, write one thing you noticed and one question you still have.']],
  ['f.bible.gospels.v1', ['What are the four Gospels?', 'The four Gospels are Matthew, Mark, Luke, and John. Each tells of Jesus’ life, teaching, death, and resurrection.']],
  ['f.anxiety.philippians.v1', ['What does Philippians 4:6–7 say?', 'Paul encourages believers to bring their needs to God with prayer and thanksgiving. He describes God’s peace as guarding hearts and minds in Christ.', 'Philippians 4:6-7']],
  ['f.psalm23.author.v1', ['Who wrote the Psalms?', 'The Psalms have several attributed authors, including David, Asaph, the sons of Korah, Moses, and Solomon. Some have no named author. Psalm 23 is attributed to David.']],
  ['f.gratitude.verse.v1', ['Is there a verse about giving thanks?', 'Psalm 100 invites worshipers to approach God with thanksgiving. You can try naming one thing you’re thankful for when you begin praying.']],
]);

/** Selects up to `limit` unique reviewed starters via weighted sampling without replacement, preferring topic diversity. */
export function starterSuggestions(options: {
  language?: string;
  limit?: number;
  random?: () => number;
} = {}): StarterSuggestionsPayload {
  const { language = 'en', limit = 4, random = Math.random } = options;
  if (language.toLowerCase() !== 'en' || limit <= 0) {
    return { catalogVersion: CHAT_SUGGESTION_CATALOG_VERSION, items: [] };
  }
  type Candidate = { id: string; text: string; topic: StarterTopic; weight: number };
  const pool: Candidate[] = [];
  for (const [id, [question, , reference, starter]] of catalog) {
    if (!starter) continue;
    if (reference && !resolvePassage(reference).verified) continue;
    pool.push({ id, text: question, topic: starter.topic, weight: starter.weight > 0 ? starter.weight : 1 });
  }
  const pickWeighted = (candidates: Candidate[]) => {
    const total = candidates.reduce((sum, item) => sum + item.weight, 0);
    let roll = random() * total;
    for (const candidate of candidates) {
      roll -= candidate.weight;
      if (roll <= 0) return candidate;
    }
    return candidates[candidates.length - 1];
  };
  const selected: StarterSuggestionItem[] = [];
  const usedTopics = new Set<StarterTopic>();
  while (selected.length < limit && pool.length > 0) {
    const diverse = pool.filter(item => !usedTopics.has(item.topic));
    const chosen = pickWeighted(diverse.length > 0 ? diverse : pool);
    selected.push({ id: chosen.id, text: chosen.text });
    usedTopics.add(chosen.topic);
    pool.splice(pool.indexOf(chosen), 1);
  }
  return { catalogVersion: CHAT_SUGGESTION_CATALOG_VERSION, items: selected };
}

export function reviewedSuggestion(id: string, version: string, message: string, language: string, translation: string) {
  if (version !== CHAT_SUGGESTION_CATALOG_VERSION || language !== 'en' || translation !== 'BSB') return;
  const entry = catalog.get(id);
  if (!entry || message !== entry[0]) return;
  const [, reply, reference, starter] = entry;
  const passage = reference ? resolvePassage(reference) : undefined;
  if (passage && !passage.verified) return;
  return {
    reply, suggestedPrayer: null, detectedEmotion: 'calm' as const, avatarExpression: 'empathetic' as const,
    crisis: false, citations: passage ? [{ reference: passage.reference, translation: passage.translation, excerpt: passage.text }] : [],
    isStarter: Boolean(starter),
  };
}
