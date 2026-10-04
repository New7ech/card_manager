// Rapports d'impression (audit automatique et rapport final) envoyés aux
// destinataires centralisés `report_recipients`, avec idempotence et
// traçabilité des échecs dans `report_dispatches/{dispatchId}`.
//
// Données personnelles minimisées : aucun nom d'étudiant, aucune image, aucun
// PDF ; seuls les identifiants des cartes RÉIMPRIMÉES sont listés.

const { FieldValue, Timestamp } = require('firebase-admin/firestore');

const KINDS = ['audit', 'final'];
const LEASE_MS = 60 * 1000;

function formatDate(value) {
  const date = value?.toDate ? value.toDate() : value instanceof Date ? value : null;
  if (!date) return 'inconnue';
  const pad = (n) => String(n).padStart(2, '0');
  return (
    `${pad(date.getUTCDate())}/${pad(date.getUTCMonth() + 1)}/${date.getUTCFullYear()} ` +
    `${pad(date.getUTCHours())}:${pad(date.getUTCMinutes())} UTC`
  );
}

const STATUS_LABELS = {
  brouillon: 'Brouillon',
  controle: 'Controle',
  pdf_prepare: 'PDF prepare',
  enregistre_local: 'Enregistre localement',
  envoye_imprimerie: "Envoye a l'imprimerie",
  impression_confirmee: 'Impression confirmee',
  annule: 'Annule',
};

/**
 * Texte du rapport d'un lot. `auditDispatch` (facultatif) : état de l'envoi
 * du rapport d'audit, mentionné dans le rapport final.
 */
function buildBatchReport({ batchId, batch, kind, auditDispatch }) {
  const items = batch.items ?? [];
  const printed = items.filter((i) => i.decision !== 'removed');
  const reprints = printed.filter((i) => i.decision === 'reprint');
  const removed = items.length - printed.length;
  const title =
    kind === 'audit'
      ? `[Audit] Impression confirmee - Lot ${batchId}`
      : `[Rapport final] Lot ${batchId}`;

  const lines = [
    title,
    `Operateur : ${batch.ownerName ?? 'inconnu'}`,
    `Cree le : ${formatDate(batch.createdAt)}`,
    `Confirme le : ${formatDate(batch.confirmedAt)}`,
    `Statut : ${STATUS_LABELS[batch.status] ?? batch.status}`,
    `Cartes imprimees : ${printed.length} (dont ${reprints.length} reimpression(s))`,
    `Cartes retirees du lot : ${removed}`,
  ];
  if (batch.cancelReason) lines.push(`Motif d'annulation : ${batch.cancelReason}`);
  if (reprints.length > 0) {
    lines.push('Reimpressions :');
    for (const item of reprints) {
      lines.push(
        `- ${item.value} (impression n.${(item.printCountAtCheck ?? 0) + 1}) - motif : ${item.reason}`,
      );
    }
  }
  if (batch.lastConflict?.cards?.length) {
    lines.push(`Conflits d'historique rencontres : ${batch.lastConflict.cards.join(', ')}`);
  }
  if (kind === 'final') {
    lines.push(
      `Rapport d'audit : ${
        auditDispatch?.status === 'sent'
          ? 'envoye'
          : auditDispatch
            ? `ECHEC (${auditDispatch.lastError ?? 'inconnu'})`
            : 'non envoye'
      }`,
    );
  }
  return lines.join('\n');
}

/** Envoi Telegram (Bot API). Le token n'apparaît jamais dans les erreurs. */
async function sendTelegram(token, chatId, text) {
  let response;
  try {
    response = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ chat_id: chatId, text, disable_notification: true }),
    });
  } catch (_) {
    throw new Error('Telegram injoignable');
  }
  if (!response.ok) {
    throw new Error(`Telegram a refuse l'envoi (HTTP ${response.status})`);
  }
}

/**
 * Envoie un rapport une seule fois par destinataire.
 * - `report_dispatches/{dispatchId}.sentTo` liste les destinataires déjà
 *   servis : une nouvelle tentative ne renvoie qu'aux destinataires en échec.
 * - Un bail (`leaseUntil`) empêche deux envois simultanés du même rapport.
 * - Tout échec (aucun destinataire, token absent, erreur Telegram) est
 *   enregistré (`status: 'failed'`) et publié dans `activity_feed`.
 *
 * @returns {{status: string, sent: number, failed: number}}
 */
async function dispatchReport({
  db,
  dispatchId,
  kind,
  text,
  ownerUid,
  ownerName,
  batchId = null,
  token,
  send = sendTelegram,
  now = () => Date.now(),
}) {
  if (!KINDS.includes(kind)) throw new Error(`Type de rapport inconnu : ${kind}`);
  const ref = db.doc(`report_dispatches/${dispatchId}`);
  const recipientsQuery = db
    .collection('report_recipients')
    .where('active', '==', true)
    .where('kinds', 'array-contains', kind);

  const claim = await db.runTransaction(async (tx) => {
    const [snap, recipientsSnap] = await Promise.all([tx.get(ref), tx.get(recipientsQuery)]);
    const current = snap.exists ? snap.data() : null;
    if (current?.status === 'sent') return { skip: 'already_sent' };
    if (current?.status === 'sending' && current.leaseUntil?.toMillis() > now()) {
      return { skip: 'in_progress' };
    }
    const sentTo = current?.sentTo ?? [];
    const recipients = recipientsSnap.docs
      .map((d) => ({ id: d.id, chatId: d.data().chatId }))
      .filter((r) => !sentTo.includes(r.id));
    tx.set(
      ref,
      {
        dispatchId,
        kind,
        batchId,
        ownerUid,
        status: 'sending',
        attempts: FieldValue.increment(1),
        sentTo,
        leaseUntil: Timestamp.fromMillis(now() + LEASE_MS),
        updatedAt: FieldValue.serverTimestamp(),
        ...(current ? {} : { createdAt: FieldValue.serverTimestamp() }),
      },
      { merge: true },
    );
    return { recipients, alreadySent: sentTo.length };
  });

  if (claim.skip) return { status: claim.skip, sent: 0, failed: 0 };

  const errors = [];
  let sent = 0;
  if (claim.recipients.length === 0 && claim.alreadySent === 0) {
    errors.push('Aucun destinataire actif configure');
  } else if (!token) {
    errors.push('Token Telegram absent du Secret Manager');
  } else {
    for (const recipient of claim.recipients) {
      try {
        await send(token, recipient.chatId, text);
        sent++;
        await ref.update({ sentTo: FieldValue.arrayUnion(recipient.id) });
      } catch (e) {
        errors.push(`${recipient.id} : ${e.message}`);
      }
    }
  }

  const ok = errors.length === 0;
  await ref.update({
    status: ok ? 'sent' : 'failed',
    lastError: ok ? FieldValue.delete() : errors.join(' ; ').slice(0, 500),
    leaseUntil: FieldValue.delete(),
    ...(ok ? { sentAt: FieldValue.serverTimestamp() } : {}),
    updatedAt: FieldValue.serverTimestamp(),
  });
  if (!ok) {
    await db.collection('activity_feed').add({
      userId: ownerUid,
      username: ownerName ?? 'systeme',
      action: 'Echec Rapport',
      details: `Rapport ${kind}${batchId ? ` du lot ${batchId}` : ''} : ${errors.join(' ; ')}`.slice(0, 500),
      count: null,
      timestamp: FieldValue.serverTimestamp(),
    });
  }
  return { status: ok ? 'sent' : 'failed', sent, failed: errors.length };
}

/** Rapport d'un lot (audit ou final), construit à partir de l'état serveur. */
async function dispatchBatchReport({ db, batchId, kind, token, send, now }) {
  const batchSnap = await db.doc(`batches/${batchId}`).get();
  if (!batchSnap.exists) throw new Error('Lot introuvable');
  const batch = batchSnap.data();
  const auditSnap =
    kind === 'final' ? await db.doc(`report_dispatches/${batchId}_audit`).get() : null;
  return dispatchReport({
    db,
    dispatchId: `${batchId}_${kind}`,
    kind,
    text: buildBatchReport({
      batchId,
      batch,
      kind,
      auditDispatch: auditSnap?.exists ? auditSnap.data() : null,
    }),
    ownerUid: batch.ownerUid,
    ownerName: batch.ownerName,
    batchId,
    token,
    send,
    now,
  });
}

/**
 * Demande d'envoi d'un rapport par un utilisateur (callable `sendReport`).
 * - `final` : propriétaire du lot ou admin, lot confirmé ou annulé.
 * - `audit` : nouvelle tentative réservée aux admins, lot confirmé.
 */
async function requestReport(db, callerUid, data, { token, send, now } = {}) {
  const { BatchError, canClasserEtudiant, isAdmin } = require('./batches');
  const kind = data?.kind;
  const batchId = data?.batchId;
  if (!KINDS.includes(kind) || typeof batchId !== 'string' || batchId.length === 0) {
    throw new BatchError('invalid-argument', 'Parametres batchId et kind requis.');
  }
  const [callerSnap, batchSnap] = await Promise.all([
    db.doc(`users/${callerUid}`).get(),
    db.doc(`batches/${batchId}`).get(),
  ]);
  const caller = callerSnap.exists ? callerSnap.data() : null;
  if (!batchSnap.exists) throw new BatchError('not-found', 'Lot introuvable.');
  const batch = batchSnap.data();

  const allowed =
    kind === 'final'
      ? isAdmin(caller) || (batch.ownerUid === callerUid && canClasserEtudiant(caller))
      : isAdmin(caller);
  if (!allowed) {
    throw new BatchError('permission-denied', "Vous n'avez pas le droit d'envoyer ce rapport.");
  }
  const ready =
    kind === 'final'
      ? ['impression_confirmee', 'annule'].includes(batch.status)
      : batch.status === 'impression_confirmee';
  if (!ready) {
    throw new BatchError('failed-precondition', "Le lot n'est pas encore termine.");
  }
  return dispatchBatchReport({ db, batchId, kind, token, send, now });
}

module.exports = {
  KINDS,
  requestReport,
  buildBatchReport,
  sendTelegram,
  dispatchReport,
  dispatchBatchReport,
  formatDate,
};
