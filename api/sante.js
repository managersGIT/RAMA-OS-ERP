// GET /api/sante : indique à la page si l'IA réelle est disponible (sans révéler de secret).
module.exports = (req, res) => {
  res.status(200).json({
    ia: !!process.env.ANTHROPIC_API_KEY,
    cle_acces: !!process.env.APP_ACCESS_KEY,
    modele: process.env.ANTHROPIC_MODEL || 'claude-sonnet-5-5',
    modele_rapide: process.env.ANTHROPIC_MODEL_FAST || 'claude-haiku-5-5',
    whatsapp: !!process.env.WHATSAPP_VERIFY_TOKEN,
    assistant: !!process.env.ANTHROPIC_API_KEY,
    supabase: !!(process.env.SUPABASE_URL && process.env.SUPABASE_SERVICE_ROLE_KEY),
    transcription: !!process.env.OPENAI_API_KEY,
    wa_envoi: !!(process.env.WHATSAPP_TOKEN && process.env.WHATSAPP_PHONE_ID),
    wa_numero: process.env.WHATSAPP_DISPLAY_NUMBER || null,
  });
};
