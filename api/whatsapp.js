// Webhook de l'API WhatsApp Business (Cloud API de Meta).
// GET  : vérification du webhook par Meta (hub.verify_token = WHATSAPP_VERIFY_TOKEN).
// POST : réception des messages et des statuts. Pour chaque message : extraction du texte, du nom du contact,
//        de l'origine publicitaire (referral : annonce Click-to-WhatsApp, ctwa_clid) et de la référence de bien
//        éventuellement présente dans le texte prérempli d'un lien wa.me. Si ANTHROPIC_API_KEY est configurée,
//        le message est classé par Claude (même tâche « classer » que la plateforme).
//        Notes vocales : téléchargées depuis Meta puis transcrites par OpenAI (OPENAI_API_KEY), darija comprise.
//        Si Supabase est configuré, chaque message est enregistré (contact, lead « WhatsApp », message) :
//        le bouton « Demandes du site » de la boîte de réception les importe dans la plateforme.
const { SYSTEM, TASKS } = require('./_prompts');
const { sb, enLigne } = require('./_outils');
const GV = () => process.env.WHATSAPP_API_VERSION || 'v23.0';

async function transcrireVocal(mediaId) {
  const tok = process.env.WHATSAPP_TOKEN, ok = process.env.OPENAI_API_KEY;
  if (!tok || !ok || !mediaId) return null;
  try {
    const m = await (await fetch(`https://graph.facebook.com/${GV()}/${mediaId}`, { headers: { authorization: `Bearer ${tok}` } })).json();
    if (!m?.url) return null;
    const a = await fetch(m.url, { headers: { authorization: `Bearer ${tok}` } });
    const buf = Buffer.from(await a.arrayBuffer()); if (buf.length > 20 * 1024 * 1024) return null;
    const mime = (m.mime_type || 'audio/ogg').split(';')[0], fd = new FormData();
    fd.append('file', new Blob([buf], { type: mime }), 'vocal.' + (mime.split('/')[1] || 'ogg'));
    fd.append('model', process.env.OPENAI_TRANSCRIBE_MODEL || 'gpt-4o-transcribe');
    fd.append('prompt', "Note vocale d'un client d'agence immobilière au Maroc ; peut mêler darija, arabe et français (quartiers, prix en dirhams).");
    const r = await fetch('https://api.openai.com/v1/audio/transcriptions', { method: 'POST', headers: { authorization: `Bearer ${ok}` }, body: fd });
    const j = await r.json(); return r.ok ? (j.text || '') : null;
  } catch { return null; }
}

async function enregistrer(rec, waId) {
  if (!enLigne()) return;
  try {
    const ag = process.env.AGENCE_ID || (await sb('agences?select=id&limit=1'))[0]?.id; if (!ag) return;
    const tel = '+' + String(rec.de).replace(/\D/g, '');
    let c = (await sb(`contacts?select=id&agence_id=eq.${ag}&telephone=eq.${encodeURIComponent(tel)}&limit=1`))[0];
    if (!c) [c] = await sb('contacts', { method: 'POST', body: JSON.stringify({ agence_id: ag, nom: rec.nom || tel, telephone: tel }) });
    const depuis = new Date(Date.now() - 30 * 864e5).toISOString();
    let l = (await sb(`leads?select=id&contact_id=eq.${c.id}&etape=not.in.(signe,perdu)&created_at=gt.${encodeURIComponent(depuis)}&order=created_at.desc&limit=1`))[0];
    if (!l) [l] = await sb('leads', { method: 'POST', body: JSON.stringify({ agence_id: ag, contact_id: c.id, canal: 'WhatsApp' + (rec.annonce ? ' — publicité' : ''), intention: rec.tri?.resume || null, criteres: rec.tri?.criteres || {} }) });
    await sb('messages', { method: 'POST', headers: { prefer: 'resolution=ignore-duplicates,return=minimal' }, body: JSON.stringify({ agence_id: ag, lead_id: l.id, sens: 'entrant', emetteur: 'client', canal: 'WhatsApp', texte: rec.audio ? null : rec.texte, transcription: rec.audio ? rec.texte : null, analyse_ia: rec.tri, wa_message_id: waId, wa_referral: rec.annonce }) });
  } catch (e) { console.log('[whatsapp] enregistrement impossible :', e.message); }
}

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
        let texte = m.text?.body || m.button?.text || m.interactive?.button_reply?.title || m.interactive?.list_reply?.title || '';
        const vocal = m.audio || m.voice;
        if (vocal && !texte) texte = (await transcrireVocal(vocal.id)) || '';
        const ref = (texte.match(/\b[A-Z]{2,4}-[A-Z]{2,8}-\d{2}\b/) || [])[0] || null;
        const rec = { de: m.from, nom: noms[m.from] || null, type: m.type, texte, audio: !!(m.audio || m.voice), horodatage: m.timestamp,
          annonce: m.referral ? { id: m.referral.source_id, url: m.referral.source_url, titre: m.referral.headline, ctwa_clid: m.referral.ctwa_clid || null } : null,
          ref_bien: ref, tri: await classer(texte) };
        out.push(rec);
        await enregistrer(rec, m.id);
        console.log('[whatsapp] message', JSON.stringify(rec));
      }
      for (const s of v.statuses || []) console.log('[whatsapp] statut', JSON.stringify({ id: s.id, statut: s.status, vers: s.recipient_id, categorie: s.pricing?.category }));
    }
    return res.status(200).json({ recu: out.length });
  }
  return res.status(405).end();
};
