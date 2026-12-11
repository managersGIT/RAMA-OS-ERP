// POST /api/wa_send  — envoi d'un message WhatsApp par la Cloud API de Meta.
// Corps : { to: "2126XXXXXXXX", text: "..." }                       → message libre (fenêtre de 24 h ouverte)
//      ou { to: "...", template: { name, lang, params: ["..."] } }   → modèle approuvé (hors fenêtre)
// Variables Vercel : WHATSAPP_TOKEN (jeton d'accès système), WHATSAPP_PHONE_ID (identifiant du numéro),
// facultatif WHATSAPP_API_VERSION (par défaut v23.0). Protégé par APP_ACCESS_KEY comme /api/ia.
module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Méthode non autorisée' });
  const token = process.env.WHATSAPP_TOKEN, phone = process.env.WHATSAPP_PHONE_ID;
  if (!token || !phone) return res.status(503).json({ error: 'WHATSAPP_TOKEN ou WHATSAPP_PHONE_ID non configuré' });
  const need = process.env.APP_ACCESS_KEY;
  if (need && req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide" });
  let b = req.body;
  if (typeof b === 'string') { try { b = JSON.parse(b || '{}'); } catch { b = {}; } }
  const to = String(b?.to || '').replace(/\D/g, '');
  if (!/^\d{8,15}$/.test(to)) return res.status(400).json({ error: 'Numéro destinataire invalide (format international, chiffres seulement)' });
  let payload;
  if (b.template?.name) {
    payload = { messaging_product: 'whatsapp', to, type: 'template', template: { name: b.template.name, language: { code: b.template.lang || 'fr' },
      components: (b.template.params || []).length ? [{ type: 'body', parameters: b.template.params.map((t) => ({ type: 'text', text: String(t).slice(0, 1000) })) }] : [] } };
  } else if (b.text && String(b.text).trim()) {
    payload = { messaging_product: 'whatsapp', to, type: 'text', text: { body: String(b.text).slice(0, 4096), preview_url: true } };
  } else return res.status(400).json({ error: 'Texte ou modèle manquant' });
  try {
    const r = await fetch(`https://graph.facebook.com/${process.env.WHATSAPP_API_VERSION || 'v23.0'}/${phone}/messages`, {
      method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: JSON.stringify(payload) });
    const j = await r.json();
    if (!r.ok) {
      const code = j?.error?.code;
      // 131047 : plus de 24 h depuis le dernier message du client → seul un modèle approuvé est accepté
      return res.status(r.status).json({ error: code === 131047 ? 'Fenêtre de 24 h fermée : envoyez un modèle approuvé' : (j?.error?.message || `Erreur Meta (${r.status})`), code });
    }
    return res.status(200).json({ ok: true, id: j?.messages?.[0]?.id });
  } catch (e) { return res.status(502).json({ error: 'API WhatsApp injoignable : ' + e.message }); }
};
