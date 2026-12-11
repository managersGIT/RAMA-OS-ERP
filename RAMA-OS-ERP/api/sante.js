// GET /api/sante : indique à la page si l'IA réelle est disponible (sans révéler de secret).
module.exports = (req, res) => {
  res.status(200).json({
    ia: !!process.env.ANTHROPIC_API_KEY,
    cle_acces: !!process.env.APP_ACCESS_KEY,
    modele: process.env.ANTHROPIC_MODEL || 'claude-sonnet-5-5',
    modele_rapide: process.env.ANTHROPIC_MODEL_FAST || 'claude-haiku-5-5',
    whatsapp: !!process.env.WHATSAPP_VERIFY_TOKEN,
  });
};
