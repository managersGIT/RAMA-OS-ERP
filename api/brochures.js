// /api/brochures — brochures PDF des programmes, stockées dans Supabase Storage (bucket public « brochures »).
//   GET                         → liste publique { stockage, brochures: [{ id, titre, programme, url, telecharger, taille, source, ajoute }] }
//   POST (en-tête x-app-key = APP_ACCESS_KEY) avec { action } :
//     signer      { nom }                          → URL d'envoi signée (le navigateur envoie le PDF directement à Supabase)
//     envoyer     { nom, base64 }                  → envoi par le serveur (secours, fichiers de moins de 3 Mo)
//     enregistrer { chemin, titre, programme, taille, source }
//     importer    { url, titre, programme }        → copie un PDF publié sur rama-advisory.com
//     modifier    { id, titre, programme }
//     supprimer   { id }
// La liste est un fichier _index.json dans le même bucket : aucune table ni migration SQL n'est nécessaire.
const SB = process.env.SUPABASE_URL, SBK = process.env.SUPABASE_SERVICE_ROLE_KEY;
const BUCKET = 'brochures', INDEX = '_index.json', MAX = 50 * 1024 * 1024;
const SOURCES = /^https:\/\/(www\.)?rama-advisory\.com\/wp-content\/uploads\/[\w\-./%]+\.pdf$/i;

const H = (x = {}) => ({ apikey: SBK, authorization: `Bearer ${SBK}`, ...x });
const pub = (chemin) => `${SB}/storage/v1/object/public/${BUCKET}/${chemin.split('/').map(encodeURIComponent).join('/')}`;
const slug = (s) => String(s || 'brochure').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/\.pdf$/i, '').replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60) || 'brochure';
const nomFichier = (s) => `${new Date().toISOString().slice(0, 10)}-${Math.random().toString(36).slice(2, 7)}-${slug(s)}.pdf`;
const titreDe = (s) => String(s || '').replace(/\.pdf$/i, '').replace(/[_-]+/g, ' ').replace(/\b(compressed|compressee)\b/gi, '').replace(/\s+/g, ' ').trim();

async function bucket() {
  const r = await fetch(`${SB}/storage/v1/bucket`, { method: 'POST', headers: H({ 'content-type': 'application/json' }),
    body: JSON.stringify({ id: BUCKET, name: BUCKET, public: true, file_size_limit: MAX, allowed_mime_types: ['application/pdf', 'application/json'] }) });
  if (!r.ok) { const t = await r.text(); if (!/exist|duplicate/i.test(t)) throw new Error(`Création du stockage impossible : ${t.slice(0, 200)}`); }
}
async function lireIndex() {
  const r = await fetch(`${SB}/storage/v1/object/authenticated/${BUCKET}/${INDEX}`, { headers: H(), cache: 'no-store' });
  if (!r.ok) return [];
  try { const j = await r.json(); return Array.isArray(j) ? j : []; } catch { return []; }
}
async function ecrireIndex(L) {
  const r = await fetch(`${SB}/storage/v1/object/${BUCKET}/${INDEX}`, { method: 'POST',
    headers: H({ 'content-type': 'application/json', 'x-upsert': 'true', 'cache-control': 'no-cache' }), body: JSON.stringify(L) });
  if (!r.ok) throw new Error(`Enregistrement de la liste impossible : ${(await r.text()).slice(0, 200)}`);
}
async function deposer(chemin, buf) {
  const r = await fetch(`${SB}/storage/v1/object/${BUCKET}/${chemin}`, { method: 'POST', headers: H({ 'content-type': 'application/pdf', 'x-upsert': 'true' }), body: buf });
  if (!r.ok) throw new Error(`Dépôt du PDF impossible : ${(await r.text()).slice(0, 200)}`);
}
const estPdf = (buf) => buf.length > 4 && buf.slice(0, 5).toString('latin1') === '%PDF-';
const vue = (b) => ({ ...b, url: pub(b.chemin), telecharger: `${pub(b.chemin)}?download=${encodeURIComponent(slug(b.titre) + '.pdf')}` });
function ajout(L, b) { L.unshift({ id: 'br' + Date.now().toString(36) + Math.random().toString(36).slice(2, 5), ajoute: new Date().toISOString(), ...b }); return L[0]; }

module.exports = async (req, res) => {
  const ok = !!(SB && SBK);
  if (req.method === 'GET') {
    res.setHeader('cache-control', 'public, s-maxage=15, stale-while-revalidate=60');
    if (!ok) return res.status(200).json({ stockage: false, brochures: [] });
    try { return res.status(200).json({ stockage: true, brochures: (await lireIndex()).map(vue) }); }
    catch (e) { return res.status(200).json({ stockage: true, brochures: [], erreur: e.message }); }
  }
  if (req.method !== 'POST') return res.status(405).json({ error: 'Méthode non autorisée' });
  const need = process.env.APP_ACCESS_KEY;
  if (!need) return res.status(503).json({ error: 'APP_ACCESS_KEY doit être définie dans Vercel' });
  if (req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide" });
  if (!ok) return res.status(503).json({ error: 'SUPABASE_URL ou SUPABASE_SERVICE_ROLE_KEY non configurée' });
  let b = req.body; if (typeof b === 'string') { try { b = JSON.parse(b || '{}'); } catch { b = {}; } }
  b = b || {};
  const prog = (p) => (p ? String(p).toUpperCase().replace(/[^A-Z]/g, '').slice(0, 4) || null : null);
  try {
    await bucket();
    switch (b.action) {
      case 'signer': {
        const chemin = nomFichier(b.nom);
        const r = await fetch(`${SB}/storage/v1/object/upload/sign/${BUCKET}/${chemin}`, { method: 'POST', headers: H({ 'content-type': 'application/json' }), body: '{}' });
        const j = await r.json().catch(() => ({}));
        if (!r.ok || !j.url) throw new Error(`URL d'envoi refusée : ${JSON.stringify(j).slice(0, 200)}`);
        return res.status(200).json({ chemin, upload: `${SB}/storage/v1${j.url}` });
      }
      case 'envoyer': {
        const buf = Buffer.from(String(b.base64 || ''), 'base64');
        if (!estPdf(buf)) return res.status(400).json({ error: "Ce fichier n'est pas un PDF" });
        const chemin = nomFichier(b.nom); await deposer(chemin, buf);
        return res.status(200).json({ chemin, taille: buf.length });
      }
      case 'enregistrer': {
        const chemin = String(b.chemin || '');
        if (!/^[\w.-]+\.pdf$/.test(chemin)) return res.status(400).json({ error: 'Chemin de fichier invalide' });
        const h = await fetch(pub(chemin), { method: 'HEAD' });
        if (!h.ok) return res.status(400).json({ error: "Le PDF n'a pas été reçu par le stockage" });
        const L = await lireIndex();
        const x = ajout(L, { titre: String(b.titre || titreDe(b.nom) || 'Brochure').slice(0, 120), programme: prog(b.programme), chemin,
          taille: Number(h.headers.get('content-length')) || Number(b.taille) || null, source: b.source || 'envoi' });
        await ecrireIndex(L); return res.status(200).json({ ok: true, brochure: vue(x) });
      }
      case 'importer': {
        const url = String(b.url || '').trim();
        if (!SOURCES.test(url)) return res.status(400).json({ error: 'Seuls les PDF publiés sur rama-advisory.com (wp-content/uploads) peuvent être importés' });
        const L = await lireIndex();
        const deja = L.find((x) => x.source === url);
        if (deja) return res.status(200).json({ ok: true, deja: true, brochure: vue(deja) });
        const r = await fetch(url, { headers: { 'user-agent': 'RAMA-OS/1.0 (import de brochures)' } });
        if (!r.ok) throw new Error(`rama-advisory.com a répondu ${r.status}`);
        const buf = Buffer.from(await r.arrayBuffer());
        if (!estPdf(buf)) throw new Error("Le fichier téléchargé n'est pas un PDF");
        if (buf.length > MAX) throw new Error('PDF trop volumineux (plus de 50 Mo)');
        const nom = decodeURIComponent(url.split('/').pop());
        const chemin = nomFichier(nom); await deposer(chemin, buf);
        const x = ajout(L, { titre: String(b.titre || titreDe(nom)).slice(0, 120), programme: prog(b.programme), chemin, taille: buf.length, source: url });
        await ecrireIndex(L); return res.status(200).json({ ok: true, brochure: vue(x) });
      }
      case 'modifier': {
        const L = await lireIndex(), x = L.find((y) => y.id === b.id);
        if (!x) return res.status(404).json({ error: 'Brochure introuvable' });
        if (b.titre !== undefined) x.titre = String(b.titre).slice(0, 120) || x.titre;
        if (b.programme !== undefined) x.programme = prog(b.programme);
        await ecrireIndex(L); return res.status(200).json({ ok: true, brochure: vue(x) });
      }
      case 'supprimer': {
        const L = await lireIndex(), x = L.find((y) => y.id === b.id);
        if (!x) return res.status(404).json({ error: 'Brochure introuvable' });
        await fetch(`${SB}/storage/v1/object/${BUCKET}`, { method: 'DELETE', headers: H({ 'content-type': 'application/json' }), body: JSON.stringify({ prefixes: [x.chemin] }) });
        await ecrireIndex(L.filter((y) => y !== x)); return res.status(200).json({ ok: true });
      }
      default: return res.status(400).json({ error: 'Action inconnue' });
    }
  } catch (e) { return res.status(502).json({ error: e.message }); }
};
