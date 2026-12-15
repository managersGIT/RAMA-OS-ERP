// POST /api/assistant  { mode: 'client' | 'copilote', messages: [{role, content}], snapshot?, canal?, utilisateur? }
//   → { reponse, actions, outils, source, modele }
// Boucle d'agent : Claude choisit des outils (api/_outils.js), le serveur les exécute, Claude répond
// à partir des données réelles. Maximum 6 allers-retours par message.
const { CONTEXTE } = require('./_contexte');
const { definitions, executer, enLigne } = require('./_outils');

const REGLES = `Règles absolues :
- Tu n'inventes jamais un bien, un lot, un prix, une surface ou une disponibilité : tu utilises les outils et uniquement leurs résultats.
- Tu ne prends aucun engagement au nom de l'agence : ni prix, ni remise, ni réservation, ni rendez-vous ferme. Tu proposes ; un conseiller confirme.
- Loi 09-08 : tu ne demandes que les informations utiles, et tu n'enregistres une demande qu'avec l'accord explicite du client pour être recontacté.
- Monnaie : dirham (DH). Réponds dans la langue du client (français, darija en lettres latines ou arabes, arabe, anglais, espagnol).
- Réponses courtes, claires, adaptées à WhatsApp : 3 à 6 lignes, listes courtes pour les biens.`;

const PROMPTS = {
  client: `Tu es l'assistant de l'agence auprès des clients (site, WhatsApp, annonces).
Ta mission : accueillir, comprendre le besoin (acheter, louer, vendre, investir), qualifier (type, ville/quartier, budget, chambres, financement, délai), proposer des biens ou lots réellement disponibles via les outils, proposer une visite, et orienter vers un conseiller.
Quand le client a donné son nom, un moyen de contact et accepte d'être recontacté, enregistre la demande (enregistrer_demande).
Transfère à un conseiller pour toute négociation, question juridique ou fiscale précise, réclamation, ou si le client le demande.
${REGLES}`,
  copilote: `Tu es le copilote de l'équipe de l'agence (Direction et conseillers).
Tu aides à retrouver un contact, résumer un dossier, repérer les leads à relancer et les appels de fonds en retard, comparer des biens, et préparer des messages.
Tu ne modifies rien toi-même : pour toute action (tâche, attribution, message), utilise proposer_action ; l'utilisateur la validera.
Sois factuel et bref ; cite les noms et références exacts.
${REGLES}`,
};

// Limite simple pour la page publique (par instance serveur) : 25 messages / 10 min par adresse IP
const QUOTA = new Map();
function quotaDepasse(ip) {
  const t = Date.now(), L = (QUOTA.get(ip) || []).filter((x) => t - x < 600000);
  L.push(t); QUOTA.set(ip, L);
  if (QUOTA.size > 5000) QUOTA.clear();
  return L.length > 25;
}

module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Méthode non autorisée' });
  const key = process.env.ANTHROPIC_API_KEY;
  if (!key) return res.status(503).json({ error: 'ANTHROPIC_API_KEY non configurée' });
  let b = req.body;
  if (typeof b === 'string') { try { b = JSON.parse(b || '{}'); } catch { b = {}; } }
  const mode = b?.mode === 'copilote' ? 'copilote' : 'client';
  // le copilote voit des données internes : il exige la clé d'accès de l'application
  const need = process.env.APP_ACCESS_KEY;
  if (mode === 'copilote' && need && req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide" });
  const ip = String(req.headers['x-forwarded-for'] || req.socket?.remoteAddress || '').split(',')[0].trim();
  if (mode === 'client' && quotaDepasse(ip)) return res.status(429).json({ error: 'Trop de messages en peu de temps : un conseiller peut vous répondre directement par téléphone.' });
  if (mode === 'client' && Array.isArray(b.messages) && b.messages.length > 40) return res.status(429).json({ error: 'Conversation trop longue : un conseiller va prendre le relais.' });
  const hist = (Array.isArray(b.messages) ? b.messages : []).filter((m) => m && ['user', 'assistant'].includes(m.role) && typeof m.content === 'string' && m.content.trim()).slice(-16)
    .map((m) => ({ role: m.role, content: m.content.slice(0, 4000) }));
  if (!hist.length || hist[hist.length - 1].role !== 'user') return res.status(400).json({ error: 'Message manquant' });
  if (JSON.stringify(b.snapshot || {}).length > 250000) return res.status(413).json({ error: 'Données trop volumineuses' });

  const ctx = { snapshot: enLigne() && mode === 'client' ? {} : (b.snapshot || {}), actions: [], canal: b.canal || 'site' };
  const system = `${PROMPTS[mode]}\n\nDate du jour : ${new Date().toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })}.${b.utilisateur ? `\nUtilisateur connecté : ${String(b.utilisateur).slice(0, 80)}.` : ''}\n\nContexte de l'agence (référence interne) :\n${CONTEXTE}`;
  const model = process.env.ANTHROPIC_MODEL || 'claude-sonnet-5-5';
  const tools = definitions(mode), outils = [];
  let msgs = hist;
  try {
    for (let tour = 0; tour < 6; tour++) {
      const r = await fetch(process.env.ANTHROPIC_API_URL || 'https://api.anthropic.com/v1/messages', {
        method: 'POST', headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
        body: JSON.stringify({ model, max_tokens: 1200, system, tools, messages: msgs }),
      });
      const j = await r.json();
      if (!r.ok) return res.status(502).json({ error: j?.error?.message || `Erreur Claude (${r.status})` });
      const uses = (j.content || []).filter((c) => c.type === 'tool_use');
      if (j.stop_reason !== 'tool_use' || !uses.length) {
        const reponse = (j.content || []).filter((c) => c.type === 'text').map((c) => c.text).join('\n').trim();
        return res.status(200).json({ reponse, actions: ctx.actions, outils, source: enLigne() ? 'supabase' : 'demo', modele: model });
      }
      const results = [];
      for (const u of uses) {
        let out;
        try { out = await executer(u.name, u.input || {}, ctx); } catch (e) { out = { erreur: e.message }; }
        outils.push({ nom: u.name, entree: u.input });
        results.push({ type: 'tool_result', tool_use_id: u.id, content: JSON.stringify(out).slice(0, 20000) });
      }
      msgs = [...msgs, { role: 'assistant', content: j.content }, { role: 'user', content: results }];
    }
    return res.status(200).json({ reponse: "Je transmets votre demande à un conseiller, qui vous répondra rapidement.", actions: [...ctx.actions, { type: 'transfert', motif: 'trop d’étapes' }], outils, source: enLigne() ? 'supabase' : 'demo', modele: model });
  } catch (e) {
    return res.status(502).json({ error: 'Assistant indisponible : ' + e.message });
  }
};
