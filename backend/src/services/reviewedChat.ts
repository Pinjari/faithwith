// Only direct requests for another explanation qualify without naming the question.
export const reviewedFeedback = /^(?:(?:i (?:still )?(?:do not|don['’]t) (?:understand|get it))|(?:that (?:was not|wasn['’]t|did not help|didn['’]t help)(?: (?:clear|helpful))?)|(?:(?:can|could) you (?:explain (?:this|that|it) (?:differently|more simply)|give (?:me )?an example))|(?:please explain (?:this|that|it) (?:differently|more simply)))[.?!]*$/iu;

export async function reviewedRequestHash(message: string) {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(message));
  return Array.from(new Uint8Array(bytes), byte => byte.toString(16).padStart(2, '0')).join('');
}

export function completeReviewedSend(db: D1Database, uid: string, sendId: string, response: unknown, assistantId: string) {
  return db.prepare(`UPDATE reviewed_chat_sends SET response_json=?3
    WHERE user_id=?1 AND send_id=?2 AND EXISTS(SELECT 1 FROM messages WHERE id=?4)`)
    .bind(uid, sendId, JSON.stringify(response), assistantId);
}

export async function writeReviewedVariant(db: D1Database, turn: {
  conversationId: string; userId: string; epoch: number; sendId: string;
  questionId: string; message: string; variants: readonly string[]; response: {
    suggestedPrayer: string | null; detectedEmotion: string; citations: unknown[];
  };
}) {
  const assistantId = crypto.randomUUID();
  const [written] = await db.batch<{role: string; content: string}>([
    db.prepare(`WITH picked AS MATERIALIZED (
      SELECT CAST(candidate.key AS INTEGER) AS variant, candidate.value AS reply
      FROM json_each(?1) AS candidate
      WHERE NOT EXISTS (
        SELECT 1 FROM messages
        WHERE conversation_id=?2 AND user_id=?3 AND reviewed_question_id=?4
          AND reviewed_variant=CAST(candidate.key AS INTEGER)
          AND created_at >= datetime('now','-30 days')
      )
      ORDER BY random() LIMIT 1
    ), turns(id,role,content,suggested_prayer,detected_emotion,citations_json,question_id,variant) AS (
      SELECT ?5,'user',?6,NULL,NULL,NULL,NULL,NULL FROM picked
      UNION ALL
      SELECT ?7,'assistant',reply,?8,?9,?10,?4,variant FROM picked
    )
    INSERT INTO messages(id,conversation_id,user_id,role,content,suggested_prayer,
      detected_emotion,citations_json,modality,reviewed_question_id,reviewed_variant)
    SELECT turns.id,?2,?3,role,content,suggested_prayer,detected_emotion,citations_json,'text',question_id,variant
    FROM turns
    WHERE EXISTS(SELECT 1 FROM users WHERE id=?3 AND chat_epoch=?11)
      AND EXISTS(SELECT 1 FROM conversations WHERE id=?2 AND user_id=?3
        AND (safety_until IS NULL OR safety_until <= datetime('now')))
    RETURNING role,content`)
      .bind(JSON.stringify(turn.variants), turn.conversationId, turn.userId, turn.questionId,
        crypto.randomUUID(), turn.message, assistantId, turn.response.suggestedPrayer,
        turn.response.detectedEmotion, JSON.stringify(turn.response.citations), turn.epoch),
    db.prepare(`UPDATE conversations SET updated_at=datetime('now') WHERE id=?1
      AND EXISTS(SELECT 1 FROM messages WHERE id=?2)`).bind(turn.conversationId, assistantId),
    db.prepare(`UPDATE reviewed_chat_sends
      SET response_json=json_set(?3,'$.reply',(SELECT content FROM messages WHERE id=?4))
      WHERE user_id=?1 AND send_id=?2 AND EXISTS(SELECT 1 FROM messages WHERE id=?4)`)
      .bind(turn.userId, turn.sendId, JSON.stringify(turn.response), assistantId),
  ]);
  return written.results.find(row => row.role === 'assistant')?.content;
}
