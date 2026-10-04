// Contenu des rapports : minimal et sans donnée personnelle superflue.
const test = require('node:test');
const assert = require('node:assert/strict');

const { buildBatchReport, formatDate } = require('../reports');
const { retentionCutoff, RETENTION_DAYS } = require('../retention');

const batch = {
  ownerName: 'amina_diallo',
  status: 'impression_confirmee',
  createdAt: new Date(Date.UTC(2026, 9, 5, 8, 30)),
  confirmedAt: new Date(Date.UTC(2026, 9, 5, 10, 5)),
  items: [
    { value: 'ETU-0001', decision: 'new', reason: '', printCountAtCheck: 0 },
    { value: 'ETU-0002', decision: 'reprint', reason: 'Carte perdue', printCountAtCheck: 1 },
    { value: 'ETU-0003', decision: 'removed', reason: '', printCountAtCheck: 2 },
  ],
};

test('rapport d\'audit : lot, operateur, dates, statut, reimpressions et motifs', () => {
  const text = buildBatchReport({ batchId: 'lot-1', batch, kind: 'audit' });
  assert.match(text, /\[Audit\] Impression confirmee - Lot lot-1/);
  assert.match(text, /Operateur : amina_diallo/);
  assert.match(text, /Cree le : 05\/10\/2026 08:30 UTC/);
  assert.match(text, /Confirme le : 05\/10\/2026 10:05 UTC/);
  assert.match(text, /Cartes imprimees : 2 \(dont 1 reimpression\(s\)\)/);
  assert.match(text, /Cartes retirees du lot : 1/);
  assert.match(text, /- ETU-0002 \(impression n\.2\) - motif : Carte perdue/);
});

test('minimisation : les cartes inedites et retirees ne sont pas listees', () => {
  const text = buildBatchReport({ batchId: 'lot-1', batch, kind: 'audit' });
  assert.doesNotMatch(text, /ETU-0001/);
  assert.doesNotMatch(text, /ETU-0003/);
});

test('rapport final : mentionne l\'etat du rapport d\'audit', () => {
  const sent = buildBatchReport({
    batchId: 'lot-1',
    batch,
    kind: 'final',
    auditDispatch: { status: 'sent' },
  });
  assert.match(sent, /\[Rapport final\] Lot lot-1/);
  assert.match(sent, /Rapport d'audit : envoye/);

  const failed = buildBatchReport({
    batchId: 'lot-1',
    batch,
    kind: 'final',
    auditDispatch: { status: 'failed', lastError: 'Aucun destinataire actif configure' },
  });
  assert.match(failed, /Rapport d'audit : ECHEC \(Aucun destinataire actif configure\)/);
});

test('date absente : signalee comme inconnue', () => {
  assert.equal(formatDate(undefined), 'inconnue');
});

test('retention : 120 jours', () => {
  const now = Date.UTC(2026, 9, 5);
  assert.equal(RETENTION_DAYS, 120);
  assert.equal(
    retentionCutoff(now).toMillis(),
    now - 120 * 24 * 60 * 60 * 1000,
  );
});
