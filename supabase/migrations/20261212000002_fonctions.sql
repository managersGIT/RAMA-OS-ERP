-- =====================================================================
-- RAMA OS — 2. Fonctions, déclencheurs et règles métier côté base
-- Les règles sensibles (double réservation, appels de fonds sans stade
-- attesté, pièces du contrat préliminaire) sont garanties ici, et non
-- seulement dans l'interface.
-- =====================================================================

-- ---------- Aides d'accès (utilisées par la sécurité ligne à ligne) ----------
create or replace function public.mon_agence() returns uuid
language sql stable security definer set search_path = '' as $$
  select m.agence_id from public.membres m
  where m.id = (select auth.uid()) and not m.suspendu
    and (m.expire_le is null or m.expire_le > now())
$$;

create or replace function public.mon_role() returns public.role_membre
language sql stable security definer set search_path = '' as $$
  select m.role from public.membres m
  where m.id = (select auth.uid()) and not m.suspendu
    and (m.expire_le is null or m.expire_le > now())
$$;

create or replace function public.est_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.mon_role() in ('super_admin','admin_adjoint'), false)
$$;

create or replace function public.est_super_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.mon_role() = 'super_admin', false)
$$;

-- ---------- updated_at automatique ----------
create or replace function public.maj_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

do $$
declare t text;
begin
  foreach t in array array['agences','membres','contacts','campagnes','biens','leads','whatsapp_modeles',
    'regles_distribution','transactions','taches','projets','planning_fonctions','programmes','lots',
    'ventes_vefa','aides_logement']
  loop
    execute format('create trigger trg_%1$s_maj before update on public.%1$I for each row execute function public.maj_updated_at()', t);
  end loop;
end $$;

-- ---------- Journal d'audit automatique ----------
create or replace function public.auditer() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r jsonb; ag uuid;
begin
  r := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  ag := (r->>'agence_id')::uuid;
  if ag is not null then
    insert into public.journal_audit (agence_id, membre_id, action, table_cible, objet_id, details)
    values (ag, (select auth.uid()), lower(tg_op), tg_table_name, r->>'id',
            case when tg_op = 'UPDATE' then jsonb_build_object('avant', to_jsonb(old), 'apres', to_jsonb(new)) else r end);
  end if;
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['membres','leads','transactions','depenses','programmes','lots','ventes_vefa',
    'stades_travaux','appels_fonds','regles_distribution']
  loop
    execute format('create trigger trg_%1$s_audit after insert or update or delete on public.%1$I for each row execute function public.auditer()', t);
  end loop;
end $$;

-- ---------- Protection des rôles ----------
-- Seul le super admin crée ou modifie un super admin adjoint ; personne ne peut se promouvoir soi-même.
create or replace function public.controler_membre() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then return new; end if;        -- service role / SQL : autorisé
  if new.role in ('super_admin','admin_adjoint') and not public.est_super_admin() then
    raise exception 'Seul le super admin peut attribuer le rôle %', new.role;
  end if;
  if tg_op = 'UPDATE' and old.role = 'super_admin' and new.role <> 'super_admin' and old.id = (select auth.uid()) then
    raise exception 'Le super admin ne peut pas retirer son propre rôle';
  end if;
  return new;
end $$;
create trigger trg_membres_controle before insert or update on public.membres
  for each row execute function public.controler_membre();

-- ---------- Leads : un conseiller ne réattribue pas ----------
create or replace function public.controler_lead() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or public.est_admin() then return new; end if;
  -- conseiller : peut seulement prendre un lead libre (« Je le prends »), jamais le donner à un autre
  if new.conseiller_id is distinct from old.conseiller_id then
    if old.conseiller_id is not null or new.conseiller_id is distinct from (select auth.uid()) then
      raise exception 'Seule la Direction peut attribuer ou réattribuer un lead';
    end if;
    new.assigne_le := now(); new.en_vivier := false;
  end if;
  return new;
end $$;
create trigger trg_leads_controle before update on public.leads
  for each row execute function public.controler_lead();

-- ---------- Promotion : statut du lot tenu à jour par la base ----------
create or replace function public.liberer_options_expirees() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  with x as (
    update public.lot_options set active = false
    where active and expire_le < now() returning lot_id)
  update public.lots l set statut = 'libre'
  from x where l.id = x.lot_id and l.statut = 'option';
  get diagnostics n = row_count;
  return n;
end $$;

-- Poser une option de 48 h (ou autre durée) : échoue si le lot n'est pas libre.
create or replace function public.poser_option(p_lot uuid, p_nom text, p_lead uuid default null, p_heures int default 48)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l public.lots; o uuid;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  perform public.liberer_options_expirees();
  select * into l from public.lots where id = p_lot for update;      -- verrou : deux postes ne peuvent pas prendre le même lot
  if l.id is null or l.agence_id <> public.mon_agence() then raise exception 'Lot introuvable'; end if;
  if l.statut <> 'libre' then raise exception 'Lot % déjà pris (%)', l.ref, l.statut; end if;
  insert into public.lot_options (agence_id, lot_id, lead_id, nom, expire_le, pose_par)
  values (l.agence_id, l.id, p_lead, p_nom, now() + make_interval(hours => p_heures), (select auth.uid()))
  returning id into o;
  update public.lots set statut = 'option' where id = l.id;
  return o;
end $$;

-- Réserver : crée le contact si besoin, la vente, l'avance de réservation et le dossier d'aide.
create or replace function public.reserver_lot(
  p_lot uuid, p_contact uuid, p_lead uuid default null, p_remise_pct numeric default 0,
  p_apport numeric default 0, p_demande_aide boolean default false)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l public.lots; v uuid; prix numeric; seuil numeric; aide numeric; pct_res numeric := 5;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  perform public.liberer_options_expirees();
  select * into l from public.lots where id = p_lot for update;
  if l.id is null or l.agence_id <> public.mon_agence() then raise exception 'Lot introuvable'; end if;
  if l.statut not in ('libre','option') then raise exception 'Lot % déjà réservé', l.ref; end if;
  select seuil_remise_pct into seuil from public.agences where id = l.agence_id;
  prix := round(l.prix * (1 - coalesce(p_remise_pct,0)/100) / 1000) * 1000;
  update public.lot_options set active = false where lot_id = l.id and active;
  insert into public.ventes_vefa (agence_id, lot_id, contact_id, lead_id, prix, remise_pct, remise_validee_par, apport)
  values (l.agence_id, l.id, p_contact, p_lead, prix, coalesce(p_remise_pct,0),
          case when coalesce(p_remise_pct,0) > seuil then (select auth.uid()) end, coalesce(p_apport,0))
  returning id into v;
  update public.lots set statut = 'reserve' where id = l.id;
  insert into public.appels_fonds (agence_id, vente_id, stade_code, montant, echeance, statut, paye_le)
  values (l.agence_id, v, 'reservation', round(prix * pct_res / 100), current_date, 'paye', current_date);
  if p_demande_aide then
    select b.montant into aide from public.bareme_aide_logement b
    where b.agence_id = l.agence_id and prix <= b.prix_max order by b.prix_max limit 1;
    if aide is not null then
      insert into public.aides_logement (vente_id, agence_id, montant) values (v, l.agence_id, aide);
    end if;
  end if;
  if p_lead is not null then
    insert into public.lead_evenements (agence_id, lead_id, auteur_id, type, texte)
    values (l.agence_id, p_lead, (select auth.uid()), 'reservation', format('Réservation du lot %s à %s DH', l.ref, prix));
  end if;
  return v;
end $$;

-- Contrat préliminaire : exige les pièces et émet les appels des stades déjà attestés.
create or replace function public.signer_preliminaire(p_vente uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare v public.ventes_vefa; l public.lots; n int := 0; s record;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  select * into v from public.ventes_vefa where id = p_vente and not annulee for update;
  if v.id is null or v.agence_id <> public.mon_agence() then raise exception 'Vente introuvable'; end if;
  if not ((v.pieces->>'descriptif')::boolean and (v.pieces->>'garantie')::boolean and (v.pieces->>'delai')::boolean) then
    raise exception 'Pièces manquantes : descriptif technique, garantie d''achèvement ou de remboursement et délai de livraison sont obligatoires';
  end if;
  select * into l from public.lots where id = v.lot_id for update;
  if l.statut <> 'reserve' then raise exception 'Le lot doit être au statut réservé'; end if;
  update public.ventes_vefa set date_preliminaire = current_date where id = v.id;
  update public.lots set statut = 'contrat_preliminaire' where id = l.id;
  for s in select * from public.stades_travaux where programme_id = l.programme_id and atteint_le is not null loop
    insert into public.appels_fonds (agence_id, vente_id, stade_code, montant, echeance)
    values (v.agence_id, v.id, s.code, round(v.prix * s.pct / 100), current_date + 15)
    on conflict (vente_id, stade_code) do nothing;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Attester un stade (PV) puis émettre les appels pour toutes les ventes sous contrat.
create or replace function public.attester_stade(p_stade uuid, p_date date, p_pv text) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.stades_travaux; prec date;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  select * into s from public.stades_travaux where id = p_stade for update;
  if s.id is null or s.agence_id <> public.mon_agence() then raise exception 'Stade introuvable'; end if;
  select atteint_le into prec from public.stades_travaux where programme_id = s.programme_id and ordre = s.ordre - 1;
  if s.ordre > 1 and prec is null then raise exception 'Le stade précédent doit être attesté d''abord'; end if;
  if coalesce(trim(p_pv),'') = '' then raise exception 'Référence du PV ou de l''attestation obligatoire'; end if;
  update public.stades_travaux set atteint_le = coalesce(p_date, current_date), pv_reference = p_pv, atteste_par = (select auth.uid())
  where id = s.id;
end $$;

create or replace function public.emettre_appels(p_stade uuid, p_delai_jours int default 15) returns int
language plpgsql security definer set search_path = '' as $$
declare s public.stades_travaux; n int;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  select * into s from public.stades_travaux where id = p_stade;
  if s.id is null or s.agence_id <> public.mon_agence() then raise exception 'Stade introuvable'; end if;
  if s.atteint_le is null then raise exception 'Stade non attesté : aucun appel de fonds ne peut être émis'; end if;
  insert into public.appels_fonds (agence_id, vente_id, stade_code, montant, echeance)
  select v.agence_id, v.id, s.code, round(v.prix * s.pct / 100), current_date + p_delai_jours
  from public.ventes_vefa v join public.lots l on l.id = v.lot_id
  where l.programme_id = s.programme_id and not v.annulee
    and l.statut in ('contrat_preliminaire','acte','livre')
  on conflict (vente_id, stade_code) do nothing;
  get diagnostics n = row_count;
  insert into public.journal_ia (agence_id, code, texte)
  values (s.agence_id, 'A7', format('%s appel(s) de fonds émis — %s', n, s.nom));
  return n;
end $$;

-- Garde-fou : refuser à la source tout appel de fonds d'un stade non attesté.
create or replace function public.controler_appel() returns trigger
language plpgsql security definer set search_path = '' as $$
declare ok boolean;
begin
  if new.stade_code in ('reservation','acte') then return new; end if;
  select s.atteint_le is not null into ok
  from public.ventes_vefa v join public.lots l on l.id = v.lot_id
  join public.stades_travaux s on s.programme_id = l.programme_id and s.code = new.stade_code
  where v.id = new.vente_id;
  if not coalesce(ok,false) then raise exception 'Stade % non attesté : appel de fonds refusé', new.stade_code; end if;
  return new;
end $$;
create trigger trg_appels_controle before insert on public.appels_fonds
  for each row execute function public.controler_appel();

-- Annuler une vente : supprime les appels non payés, libère le lot.
create or replace function public.annuler_vente(p_vente uuid) returns numeric
language plpgsql security definer set search_path = '' as $$
declare v public.ventes_vefa; a_restituer numeric;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  select * into v from public.ventes_vefa where id = p_vente and not annulee for update;
  if v.id is null or v.agence_id <> public.mon_agence() then raise exception 'Vente introuvable'; end if;
  select coalesce(sum(montant),0) into a_restituer from public.appels_fonds where vente_id = v.id and statut = 'paye';
  update public.appels_fonds set statut = 'annule' where vente_id = v.id and statut = 'emis';
  update public.ventes_vefa set annulee = true, annulee_le = current_date where id = v.id;
  update public.lots set statut = 'libre' where id = v.lot_id;
  return a_restituer;                      -- montant à restituer selon le contrat
end $$;

-- ---------- Vues de pilotage ----------
create or replace view public.v_programmes_synthese with (security_invoker = true) as
select p.id, p.agence_id, p.nom, p.code,
  count(l.*)                                                    as lots,
  count(l.*) filter (where l.statut in ('reserve','contrat_preliminaire','acte','livre')) as lots_vendus,
  count(l.*) filter (where l.statut = 'libre')                  as lots_libres,
  count(l.*) filter (where l.statut = 'option')                 as options,
  round(100.0 * count(l.*) filter (where l.statut in ('reserve','contrat_preliminaire','acte','livre')) / nullif(count(l.*),0)) as taux_commercialisation,
  (select coalesce(sum(a.montant),0) from public.appels_fonds a join public.ventes_vefa v on v.id = a.vente_id join public.lots x on x.id = v.lot_id
     where x.programme_id = p.id and a.statut = 'paye')        as encaisse,
  (select count(*) from public.appels_fonds a join public.ventes_vefa v on v.id = a.vente_id join public.lots x on x.id = v.lot_id
     where x.programme_id = p.id and a.statut = 'emis' and a.echeance < current_date) as appels_en_retard
from public.programmes p left join public.lots l on l.programme_id = p.id
group by p.id;

create or replace view public.v_appels_en_retard with (security_invoker = true) as
select a.*, l.ref as lot_ref, c.nom as acquereur, c.telephone, current_date - a.echeance as jours_retard
from public.appels_fonds a
join public.ventes_vefa v on v.id = a.vente_id
join public.lots l on l.id = v.lot_id
join public.contacts c on c.id = v.contact_id
where a.statut = 'emis' and a.echeance < current_date;

-- ---------- Droits d'exécution ----------
revoke execute on function public.liberer_options_expirees() from public, anon;
revoke execute on function public.poser_option(uuid,text,uuid,int), public.reserver_lot(uuid,uuid,uuid,numeric,numeric,boolean),
  public.signer_preliminaire(uuid), public.attester_stade(uuid,date,text), public.emettre_appels(uuid,int),
  public.annuler_vente(uuid) from public, anon;
grant execute on function public.poser_option(uuid,text,uuid,int), public.reserver_lot(uuid,uuid,uuid,numeric,numeric,boolean),
  public.signer_preliminaire(uuid), public.attester_stade(uuid,date,text), public.emettre_appels(uuid,int),
  public.annuler_vente(uuid), public.liberer_options_expirees() to authenticated;

-- ---------- Valeurs par défaut à la création ----------
-- Nouveau programme : stades de travaux types répartis jusqu'à la livraison (modifiables)
create or replace function public.stades_par_defaut() returns trigger
language plpgsql security definer set search_path = '' as $$
declare n int := greatest(60, coalesce(new.livraison, current_date + 540) - current_date);
begin
  insert into public.stades_travaux (agence_id, programme_id, code, nom, ordre, pct, prevu_le) values
    (new.agence_id, new.id, 'fondations',   'Achèvement des fondations au niveau du rez-de-chaussée', 1, 20, current_date + round(n*.15)::int),
    (new.agence_id, new.id, 'grosoeuvre',   'Achèvement du gros œuvre',                                2, 20, current_date + round(n*.50)::int),
    (new.agence_id, new.id, 'secondoeuvre', 'Achèvement du second œuvre',                              3, 20, current_date + round(n*.80)::int),
    (new.agence_id, new.id, 'achevement',   'Achèvement des travaux (finitions)',                      4, 15, coalesce(new.livraison, current_date + n));
  return new;
end $$;
create trigger trg_programmes_stades after insert on public.programmes
  for each row execute function public.stades_par_defaut();

-- Nouvelle agence : barème de l'aide directe au logement (paramétrable)
create or replace function public.bareme_par_defaut() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.bareme_aide_logement (agence_id, prix_max, montant) values (new.id, 300000, 100000), (new.id, 700000, 70000);
  return new;
end $$;
create trigger trg_agences_bareme after insert on public.agences
  for each row execute function public.bareme_par_defaut();

-- Rattacher un compte existant (créé dans Authentication) comme super admin d'une agence.
-- À lancer dans l'éditeur SQL de Supabase (clé de service), jamais depuis l'application.
create or replace function public.installer_super_admin(p_email text, p_nom text, p_agence uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare u uuid;
begin
  select id into u from auth.users where lower(email) = lower(p_email);
  if u is null then raise exception 'Aucun compte % dans Authentication > Users', p_email; end if;
  insert into public.membres (id, agence_id, nom, role, droits) values (u, p_agence, p_nom, 'super_admin', '{}')
  on conflict (id) do update set role = 'super_admin', agence_id = excluded.agence_id;
  return u;
end $$;
revoke execute on function public.installer_super_admin(text,text,uuid) from public, anon, authenticated;
