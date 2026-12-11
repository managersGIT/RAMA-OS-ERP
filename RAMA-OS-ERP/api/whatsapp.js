// Webhook de l'API WhatsApp Business (Cloud API de Meta).
// GET  : vérification du webhook par Meta (hub.verify_token = WHATSAPP_VERIFY_TOKEN).
// POST : réception des messages. Étape 1 (actuelle) : journalisation dans les logs Vercel.
//        Étape suivante : enregistrement dans Supabase, tri par /api/ia, réponse via l'API Graph.
module.exports = async (req, res) => {
  if (req.method === 'GET') {
    const q = req.query || Object.fromEntries(new URL(req.url, 'http://x').searchParams);
    if (q['hub.mode'] === 'subscribe' && q['hub.verify_token'] && q['hub.verify_token'] === process.env.WHATSAPP_VERIFY_TOKEN) {
      return res.status(200).send(q['hub.challenge']);
    }
    return res.status(403).send('Vérification refusée');
  }
  if (req.method === 'POST') {
    let body = req.body;
    if (typeof body === 'string') { try { body = JSON.parse(body || '{}'); } catch { body = {}; } }
    const msgs = (body?.entry || []).flatMap((e) => (e.changes || []).flatMap((c) => c.value?.messages || []));
    for (const m of msgs) {
      console.log('[whatsapp] message', JSON.stringify({ de: m.from, type: m.type, texte: m.text?.body, audio: !!m.audio, horodatage: m.timestamp }));
    }
    return res.status(200).json({ recu: msgs.length });
  }
  return res.status(405).end();
};
