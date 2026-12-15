// POST /api/transcrire  { audio_base64, mime }  →  { texte, langue }
// Transcription des notes vocales (WhatsApp, darija comprise) avec l'API OpenAI.
// Variable Vercel : OPENAI_API_KEY ; facultatif OPENAI_TRANSCRIBE_MODEL (défaut gpt-4o-transcribe).
module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Méthode non autorisée' });
  const key = process.env.OPENAI_API_KEY;
  if (!key) return res.status(503).json({ error: 'OPENAI_API_KEY non configurée' });
  const need = process.env.APP_ACCESS_KEY;
  if (need && req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide" });
  let b = req.body;
  if (typeof b === 'string') { try { b = JSON.parse(b || '{}'); } catch { b = {}; } }
  if (!b?.audio_base64) return res.status(400).json({ error: 'Audio manquant' });
  const buf = Buffer.from(b.audio_base64, 'base64');
  if (buf.length > 20 * 1024 * 1024) return res.status(413).json({ error: 'Fichier audio trop volumineux (20 Mo max)' });
  const mime = b.mime || 'audio/ogg', ext = (mime.split('/')[1] || 'ogg').split(';')[0];
  const fd = new FormData();
  fd.append('file', new Blob([buf], { type: mime }), 'note.' + ext);
  fd.append('model', process.env.OPENAI_TRANSCRIBE_MODEL || 'gpt-4o-transcribe');
  fd.append('prompt', "Note vocale d'un client d'agence immobilière au Maroc ; peut mêler darija, arabe et français (quartiers de Casablanca, prix en dirhams).");
  try {
    const r = await fetch('https://api.openai.com/v1/audio/transcriptions', { method: 'POST', headers: { authorization: `Bearer ${key}` }, body: fd });
    const j = await r.json();
    if (!r.ok) return res.status(502).json({ error: j?.error?.message || `Erreur OpenAI (${r.status})` });
    return res.status(200).json({ texte: j.text || '', langue: j.language || null });
  } catch (e) { return res.status(502).json({ error: 'Transcription indisponible : ' + e.message }); }
};
