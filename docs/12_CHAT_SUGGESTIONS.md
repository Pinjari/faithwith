# Chat suggestions: proposed Worker contract (2026-11-24)

Status: implemented locally. Starters supplied by the Worker send their ID and
catalog version on tap. Enable metadata for bundled suggestions with
`--dart-define=CHAT_SUGGESTION_IDS=true`. The Worker bundles 13 authored
English/BSB answers. Context-dependent suggestions use ordinary Chat.

## What the app does

- Empty Chat: a horizontal carousel of starter questions
  (`lib/core/chat_suggestions.dart`, `starter: true`).
- After a completed reply: up to three follow-ups whose topic keywords appear
  in that reply (weight 2) or the question it answered (weight 1); ties keep
  catalog order. Hidden when nothing matches, while waiting, after Photo
  study, and for any reply with `crisis: true` or `safety: true`. An id
  already asked in the conversation is not offered again.
- A tap goes through the same send path as typed text: consent, immediate
  bubble, waiting bead, Retry, history, conversation id. The composer draft is
  untouched.

## Request for reviewed suggestions

```json
POST /v1/chat
{
  "message": "Where should I begin reading the Bible?",
  "includePrayer": true,
  "includeAudio": false,
  "conversationId": "optional, as today",
  "language": "en",
  "suggestion": { "id": "s.bible.where-to-begin.v1", "catalogVersion": "2026-11-24.1" }
}
```

Context-bound suggestions (`contextFree: false`, e.g. "What is one small step
I can take today?") never carry `suggestion`: they are ordinary messages
answered in context.

Worker validation: `suggestion` optional, `.strict()`, `id` matches
`^[sf]\.[a-z0-9-]+\.[a-z0-9-]+\.v\d+$` (≤ 80), `catalogVersion` ≤ 32. Serve a
reviewed answer only when **all** hold:

1. The id is in the Worker's reviewed catalog for that `catalogVersion` and
   language, and `message` equals the reviewed wording exactly (after trim).
2. Immediate crisis checks clear, conversation ownership is verified, and the
   conversation has no active `safety_until`. A reviewed starter (`s.*`) can
   return its saved reply at the text quota cap without using either allowance.
   Other requests, including reviewed follow-ups, use ordinary quota checks.
3. Requests without an eligible match use the normal Chat path.

## Response

The ordinary Chat reply, using the same JSON or SSE completion shape.

Store the turn in the person's history as usual (both the question and the
reviewed reply), so follow-ups and Continue last chat keep working.

## Shared cache rules

- Cache key: `(suggestion id, catalogVersion, language, translation)`. Value:
  the reviewed public reply and its verified citations only.
- Never cache or key on the person's own words, generated personal replies,
  conversation history, Noah's notes, prayers or journal content, mood, or
  account data. A request whose `message` differs from the reviewed wording
  is not a cache hit.
- Reviewed answers carry no personal prayer and no "I remember" language.

## Sample catalog (ids are stable; the app ships this wording)

| id | text | contextFree |
| --- | --- | --- |
| s.prayer.how-to-start.v1 | How do I start praying when I don’t know what to say? | yes |
| s.bible.where-to-begin.v1 | Where should I begin reading the Bible? | yes |
| s.anxiety.verses.v1 | What does the Bible say about worry and anxiety? | yes |
| s.psalm23.meaning.v1 | What does Psalm 23 mean? | yes |
| s.grace.meaning.v1 | What is grace, in simple words? | yes |
| s.gratitude.practice.v1 | How can I practice gratitude this week? | yes |
| f.prayer.short-example.v1 | Can you show me a short example of a prayer? | no |
| f.prayer.lords-prayer.v1 | What is the Lord’s Prayer? | yes |
| f.prayer.daily-habit.v1 | How can I make prayer a daily habit? | yes |
| f.bible.reading-plan.v1 | Can you suggest a simple reading plan? | yes |
| f.bible.gospels.v1 | What are the four Gospels? | yes |
| f.anxiety.philippians.v1 | What does Philippians 4:6–7 say? | yes |
| f.anxiety.next-step.v1 | What is one small step I can take today? | no |
| f.psalm23.author.v1 | Who wrote the Psalms? | yes |
| f.grace.forgive-others.v1 | How do I forgive someone who hurt me? | no |
| f.gratitude.verse.v1 | Is there a verse about giving thanks? | yes |
| f.general.explain-more.v1 | Can you explain that more simply? | no |

The bundled catalog covers the 13 context-free entries above. Scripture cards
are resolved from the verified local BSB source for Psalm 23 and Philippians
4:6–7. The Lord’s Prayer and gratitude entries use prose summaries.
Changing a question’s wording means a new ID (`.v2`).

## Starter Rotation Endpoint (`GET /v1/chat/suggestions?kind=starter`)

Status: implemented locally in Worker and Flutter client; no deploy.

- `GET /v1/chat/suggestions?kind=starter`
- Response (`200 OK`, `Cache-Control: no-store`):

```json
{
  "catalogVersion": "2026-11-24.1",
  "items": [
    { "id": "s.prayer.how-to-start.v1", "text": "How do I start praying when I don’t know what to say?" },
    { "id": "s.bible.where-to-begin.v1", "text": "Where should I begin reading the Bible?" },
    { "id": "s.anxiety.verses.v1", "text": "What does the Bible say about worry and anxiety?" },
    { "id": "s.grace.meaning.v1", "text": "What is grace, in simple words?" }
  ]
}
```

- The Worker selects up to 4 distinct approved starters across topics (weighted random without replacement using editorial weights, or approved aggregate tap counts without personal data).
- The Flutter client fetches asynchronously on empty Chat / `New chat`, caches only the public snapshot (`catalogVersion` + `items`), never reorders chips once the user interacts or after the settle grace window, and falls back to the cached snapshot or weighted bundled starters when offline or unimplemented (`404`).
- Tapping any returned item sends its exact `text`, `id`, and returned `catalogVersion` through `POST /v1/chat`, falling back to normal Chat generation if ineligible (`400`, stale version, or unsupported language/translation).

## Reply variants for repeat questions

The local pilot stores four replies per eligible question in the Worker catalog.
Five existing English BSB starters support variants. Keep
the facts and verified Scripture references consistent. Vary the explanation
with a plain-language version, an example, a short takeaway, and a fuller
explanation. Use the same question identity for starter taps and exact matches
to approved typed questions. Added personal context follows ordinary Chat.

Within one conversation, choose randomly among replies whose variant IDs have
yet to be used for that question. Record the question and variant IDs on the
assistant message. Choose an unused variant and write the turn atomically in
D1 so parallel requests cannot choose the same reply. Use one stable send ID
per deliberate send, scoped to the signed-in user. Reuse it on retries, including
a first send whose response and conversation ID were lost. An in-progress retry must not
start another Gemini call or consume another variant. A deliberate resend
gets a new send ID. New Chat starts with four available variants. Variant
tracking and retries follow the existing chat retention and deletion rules.
Flutter sends the ID in the `X-Client-Turn-Id` header. Clients without this
header keep their existing behavior. Apply migration `0009` before running the
updated Worker.

After the fourth distinct reply, send the next eligible repeat through the
normal Gemini path, skipping the secondary reviewed lookup. Route to Gemini
earlier if the user explicitly says the earlier answer was unclear or unhelpful,
or asks for a different explanation. Link feedback to an explicitly named
question or a direct follow-up to the prior answer. When the target is unclear,
use ordinary Chat without attaching a question's reviewed replies. Repetition
alone does not establish frustration. An early Gemini reply uses no cached
variant. A later plain repeat can still use the remaining variants.

For either route to Gemini, pass the actual reviewed replies already delivered
for this question in this conversation, up to four, in a bounded field. The
regular recent-history window can omit earlier replies. If the user raised a
concern, include the relevant feedback and ask Gemini to acknowledge it briefly
and kindly before trying a different explanation or example. Avoid assigning an
emotion the user did not express. Keep the existing verified citation and
safety rules. If Gemini is unavailable or the normal quota is exhausted, use
the usual error or limit response without recycling a used variant. On an
exact repeat of a prior answer, ask what part needs a different explanation
without automatically making another Gemini call. Generated replies stay in
the conversation history.

Verify four distinct reviewed replies with zero Gemini calls on plain repeats,
then a fifth request carrying the four earlier texts. Verify that explicit
feedback can reach Gemini earlier with only the answers already given and the
relevant concern, then verify that a plain repeat resumes the unused variants.
Cover unrelated feedback, intervening messages, parallel sends, duplicate and
lost responses, deletion, New Chat, safety overrides and exhaustion at the
quota cap. Automated route tests use SQLite and a mocked Gemini gateway.
