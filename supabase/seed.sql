-- =====================================================================
-- RAMA OS — initialisation (à lancer dans Supabase › SQL Editor)
-- Prérequis : avoir créé le compte du super admin dans
-- Authentication › Users › Add user.
--
-- Choix du compte :
--   • si v_email ci-dessous est renseigné, ce compte est utilisé ;
--   • sinon, le script prend le compte le plus récemment créé
--     (son e-mail est affiché à la fin) ;
--   • s'il n'y a encore aucun compte, l'agence est installée quand même :
--     créez le compte, puis relancez le script pour rattacher le super admin.
-- Le script peut être relancé sans risque : il ne crée rien en double.
-- =====================================================================
do $$
declare
  v_email text := '';                 -- facultatif : ex. 'sf@rama-immo.ma'
  v_nom   text := 'S.F';
  ag uuid; u uuid; mail text;
begin
  -- 1. Compte du super admin
  if coalesce(trim(v_email), '') <> '' then
    select id, email into u, mail from auth.users where lower(email) = lower(trim(v_email));
    if u is null then raise exception 'Aucun compte % dans Authentication › Users', v_email; end if;
  else
    select id, email into u, mail from auth.users order by created_at desc nulls last limit 1;
  end if;

  -- 2. Agence (réutilisée si elle existe déjà)
  select id into ag from public.agences where nom = 'RAMA Immo Stratégie';
  if ag is null then
    insert into public.agences (nom, horaires)
    values ('RAMA Immo Stratégie', '{"lun-ven":"09:00-19:00","sam":"09:30-13:30"}')
    returning id into ag;
  end if;

  -- 3. Équipes
  insert into public.equipes (agence_id, nom)
  values (ag, 'Résidentiel Casablanca'), (ag, 'Haut de gamme'), (ag, 'Industriel & bureaux')
  on conflict (agence_id, nom) do nothing;

  -- 4. Modèles WhatsApp (à soumettre ensuite à Meta)
  insert into public.whatsapp_modeles (agence_id, nom, categorie, langue, statut, corps) values
   (ag,'relance_sans_reponse','utilite','fr','en_attente','Bonjour {{1}}, c''est {{2}} de RAMA Immo Stratégie. Je reviens vers vous au sujet de votre recherche. Souhaitez-vous que nous en parlions aujourd''hui ?'),
   (ag,'confirmation_visite','utilite','fr','en_attente','Bonjour {{1}}, votre visite du bien {{2}} est confirmée le {{3}}. Répondez à ce message pour la déplacer.'),
   (ag,'documents_manquants','utilite','fr','en_attente','Bonjour {{1}}, pour avancer sur votre dossier il nous manque : {{2}}. Vous pouvez nous les envoyer ici.'),
   (ag,'appel_de_fonds','utilite','fr','en_attente','Bonjour {{1}}, le stade « {{2}} » de votre résidence est atteint. Conformément à votre contrat, un règlement de {{3}} DH est attendu avant le {{4}}.'),
   (ag,'nouveau_bien_compatible','marketing','fr','en_attente','Bonjour {{1}}, un nouveau bien correspond à votre recherche : {{2}}. Voulez-vous recevoir la fiche et organiser une visite ?')
  on conflict (agence_id, nom, langue) do nothing;

  -- 5. Super admin (si aucun compte n'existe encore : créez-le, puis relancez ce script)
  if u is null then
    raise notice 'Agence installée. AUCUN COMPTE dans Authentication › Users : créez le compte du super admin puis relancez ce script.';
  else
    perform public.installer_super_admin(mail, v_nom, ag);
    raise notice 'Installation terminée : agence RAMA Immo Stratégie, super admin % (%)', v_nom, mail;
  end if;
end $$;

-- Vérification (s'affiche dans les résultats)
select a.nom as agence, coalesce(m.nom, '⚠ aucun — créez le compte puis relancez') as super_admin, u.email,
  (select count(*) from public.equipes e where e.agence_id = a.id) as equipes,
  (select count(*) from public.whatsapp_modeles w where w.agence_id = a.id) as modeles_whatsapp,
  (select count(*) from public.bareme_aide_logement b where b.agence_id = a.id) as bareme_aide
from public.agences a
left join public.membres m on m.agence_id = a.id and m.role = 'super_admin'
left join auth.users u on u.id = m.id
where a.nom = 'RAMA Immo Stratégie';
