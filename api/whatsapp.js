// Webhook de l'API WhatsApp Business (Cloud API de Meta).
// GET  : vérification du webhook par Meta (hub.verify_token = WHATSAPP_VERIFY_TOKEN).
// POST : réception des messages et des statuts. Pour chaque message : extraction du texte, du nom du contact,
//        de l'origine publicitaire (referral : annonce Click-to-WhatsApp, ctwa_clid) et de la référence de bien
//        éventuellement présente dans le texte prérempli d'un lien wa.me. Si ANTHROPIC_API_KEY est configurée,
//        le message est classé par Claude (même tâche « classer » que la plateforme).
//        Étape suivante (Supabase) : enregistrer ces éléments pour qu'ils apparaissent dans la boîte de réception.
const { SYSTEM, TASKS } = require('./_prompts');

async function classer(texte) {
  const key = process.env.ANTHROPIC_API_KEY; if (!key || !texte) return null;
  const t = TASKS.classer;
  try {
    const r = await fetch(process.env.ANTHROPIC_API_URL || 'https://api.anthropic.com/v1/messages', {
      method: 'POST', headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
      body: JSON.stringify({ model: process.env.ANTHROPIC_MODEL_FAST || 'claude-haiku-5-5', max_tokens: t.max || 400, system: SYSTEM + '\n\n' + t.system, messages: [{ role: 'user', content: t.user({ canal: 'WhatsApp', message: texte }) }] }) });
    const j = await r.json(); const s = (j.content || []).map((c) => c.text || '').join('');
    const a = s.indexOf('{'), b = s.lastIndexOf('}'); return a >= 0 ? JSON.parse(s.slice(a, b + 1)) : null;
  } catch { return null; }
}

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
    const values = (body?.entry || []).flatMap((e) => (e.changes || []).map((c) => c.value || {}));
    const out = [];
    for (const v of values) {
      const noms = Object.fromEntries((v.contacts || []).map((c) => [c.wa_id, c.profile?.name]));
      for (const m of v.messages || []) {
        const texte = m.text?.body || m.button?.text || m.interactive?.button_reply?.title || m.interactive?.list_reply?.title || '';
        const ref = (texte.match(/\b[A-Z]{2,4}-[A-Z]{2,8}-\d{2}\b/) || [])[0] || null;
        const rec = { de: m.from, nom: noms[m.from] || null, type: m.type, texte, audio: !!(m.audio || m.voice), horodatage: m.timestamp,
          annonce: m.referral ? { id: m.referral.source_id, url: m.referral.source_url, titre: m.referral.headline, ctwa_clid: m.referral.ctwa_clid || null } : null,
          ref_bien: ref, tri: await classer(texte) };
        out.push(rec);
        console.log('[whatsapp] message', JSON.stringify(rec));
      }
      for (const s of v.statuses || []) console.log('[whatsapp] statut', JSON.stringify({ id: s.id, statut: s.status, vers: s.recipient_id, categorie: s.pricing?.category }));
    }
    return res.status(200).json({ recu: out.length });
  }
  return res.status(405).end();
};
