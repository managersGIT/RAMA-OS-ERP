-- RAMA OS — installation complète (migrations 1 à 7). À coller dans Supabase › SQL Editor › New query, puis Run.

-- >>> 20261212000001_schema.sql
-- =====================================================================
-- RAMA OS — schéma de la base (Supabase / PostgreSQL)
-- 1. Tables et contraintes
-- Conventions : noms en français, snake_case ; chaque table métier porte
-- agence_id (plateforme prête à accueillir plusieurs agences) ;
-- horodatages en timestamptz ; montants en numeric(14,2) (dirhams).
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Types ----------
create type role_membre       as enum ('super_admin', 'admin_adjoint', 'conseiller');
create type etape_lead        as enum ('nouveau', 'qualifie', 'visite', 'offre', 'compromis', 'signe', 'perdu');
create type temperature_lead  as enum ('chaud', 'tiede', 'froid');
create type sens_message      as enum ('entrant', 'sortant');
create type emetteur_message  as enum ('client', 'conseiller', 'assistant_ia', 'systeme');
create type etape_transaction as enum ('offre', 'negociation', 'compromis', 'financement', 'acte', 'signe', 'annule');
create type statut_lot        as enum ('libre', 'option', 'reserve', 'contrat_preliminaire', 'acte', 'livre');
create type statut_appel      as enum ('emis', 'paye', 'annule');
create type statut_aide       as enum ('a_deposer', 'deposee', 'accordee', 'versee', 'refusee');
create type categorie_modele  as enum ('utilite', 'marketing');
create type statut_modele     as enum ('en_attente', 'approuve', 'refuse');

-- ---------- Agence et équipe ----------
create table agences (
  id            uuid primary key default gen_random_uuid(),
  nom           text not null,
  whatsapp_numero text,                       -- format international sans + (liens wa.me)
  horaires      jsonb not null default '{}',
  seuil_remise_pct numeric(5,2) not null default 3,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table equipes (
  id         uuid primary key default gen_random_uuid(),
  agence_id  uuid not null references agences(id) on delete cascade,
  nom        text not null,
  created_at timestamptz not null default now(),
  unique (agence_id, nom)
);

-- Un membre = un compte Supabase Auth (même identifiant que auth.users.id)
create table membres (
  id          uuid primary key references auth.users(id) on delete cascade,
  agence_id   uuid not null references agences(id) on delete cascade,
  nom         text not null,
  role        role_membre not null default 'conseiller',
  equipe_id   uuid references equipes(id) on delete set null,
  poste       text,
  couleur     text default '#2F4A75',
  capacite    int not null default 20 check (capacite >= 0),   -- leads actifs max
  langues     text[] not null default '{fr}',
  zones       text[] not null default '{}',
  droits      text[] not null default '{inbox,leads,ventes,agenda}', -- pages des conseillers
  disponible  boolean not null default true,
  suspendu    boolean not null default false,
  expire_le   timestamptz,                    -- accès temporaire
  derniere_connexion timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index on membres (agence_id);

-- ---------- CRM ----------
create table contacts (
  id            uuid primary key default gen_random_uuid(),
  agence_id     uuid not null references agences(id) on delete cascade,
  nom           text not null,
  telephone     text,
  email         text,
  langue        text default 'fr',
  consentement  boolean not null default false,   -- loi 09-08
  consentement_le timestamptz,
  consentement_source text,
  notes         text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index on contacts (agence_id);
create index on contacts (agence_id, telephone);
create index contacts_nom_trgm on contacts using gin (to_tsvector('simple', coalesce(nom,'') || ' ' || coalesce(telephone,'') || ' ' || coalesce(email,'')));

create table campagnes (
  id         uuid primary key default gen_random_uuid(),
  agence_id  uuid not null references agences(id) on delete cascade,
  nom        text not null,
  type       text,
  canal      text,
  budget     numeric(14,2) not null default 0,
  depense    numeric(14,2) not null default 0,
  statut     text not null default 'active',
  debut      date,
  fin        date,
  code_lien  text,                                -- ex. C-C1, reconnu dans les messages wa.me
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (agence_id, code_lien)
);

create table biens (
  id            uuid primary key default gen_random_uuid(),
  agence_id     uuid not null references agences(id) on delete cascade,
  ref           text not null,                    -- ex. PH-AINDIAB-03
  titre         text not null,
  type          text not null,
  operation     text not null default 'vente' check (operation in ('vente','location')),
  ville         text,
  quartier      text,
  prix          numeric(14,2),
  surface       numeric(10,2),
  chambres      int,
  statut        text not null default 'En ligne',
  mandat_type   text,
  mandat_fin    date,
  proprietaire_id uuid references contacts(id) on delete set null,
  conseiller_id uuid references membres(id) on delete set null,
  description   text,
  photos        jsonb not null default '[]',
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (agence_id, ref)
);

create table leads (
  id             uuid primary key default gen_random_uuid(),
  agence_id      uuid not null references agences(id) on delete cascade,
  contact_id     uuid not null references contacts(id) on delete cascade,
  profil         text not null default 'Acquéreur',   -- Acquéreur, Vendeur, Bailleur, Locataire
  intention      text,
  canal          text,
  campagne_id    uuid references campagnes(id) on delete set null,
  bien_id        uuid references biens(id) on delete set null,
  conseiller_id  uuid references membres(id) on delete set null,
  etape          etape_lead not null default 'nouveau',
  temperature    temperature_lead,
  criteres       jsonb not null default '{}',          -- type, ville, quartier, budget, chambres…
  en_vivier      boolean not null default false,
  assigne_le     timestamptz,
  premiere_reponse_le timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index on leads (agence_id, etape);
create index on leads (conseiller_id);
create index on leads (contact_id);

-- Historique d'un lead (attributions, étapes, notes…)
create table lead_evenements (
  id          bigint generated always as identity primary key,
  agence_id   uuid not null references agences(id) on delete cascade,
  lead_id     uuid not null references leads(id) on delete cascade,
  auteur_id   uuid references membres(id) on delete set null,
  type        text not null,          -- attribution, etape, note, option, reservation…
  texte       text not null,
  created_at  timestamptz not null default now()
);
create index on lead_evenements (lead_id, created_at desc);

create table messages (
  id            uuid primary key default gen_random_uuid(),
  agence_id     uuid not null references agences(id) on delete cascade,
  lead_id       uuid not null references leads(id) on delete cascade,
  sens          sens_message not null,
  emetteur      emetteur_message not null,
  membre_id     uuid references membres(id) on delete set null,
  canal         text not null default 'WhatsApp',
  texte         text,
  audio_url     text,
  transcription text,
  analyse_ia    jsonb,                  -- intention, urgence, langue (A2)
  wa_message_id text unique,            -- identifiant Meta, évite les doublons du webhook
  wa_referral   jsonb,                  -- annonce Click-to-WhatsApp d'origine
  created_at    timestamptz not null default now()
);
create index on messages (lead_id, created_at);
create index on messages (agence_id, created_at desc);

create table whatsapp_modeles (
  id         uuid primary key default gen_random_uuid(),
  agence_id  uuid not null references agences(id) on delete cascade,
  nom        text not null check (nom ~ '^[a-z0-9_]+$'),
  categorie  categorie_modele not null default 'utilite',
  langue     text not null default 'fr',
  statut     statut_modele not null default 'en_attente',
  corps      text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (agence_id, nom, langue)
);

create table regles_distribution (
  id          uuid primary key default gen_random_uuid(),
  agence_id   uuid not null references agences(id) on delete cascade,
  nom         text not null,
  ordre       int not null default 100,
  conditions  jsonb not null default '{}',   -- profils, canaux, langues, villes, budget min/max
  mode        text not null default 'tourniquet' check (mode in ('tourniquet','membre','equipe','vivier')),
  equipe_id   uuid references equipes(id) on delete set null,
  membre_id   uuid references membres(id) on delete set null,
  actif       boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- ---------- Ventes (agence) ----------
create table transactions (
  id               uuid primary key default gen_random_uuid(),
  agence_id        uuid not null references agences(id) on delete cascade,
  bien_id          uuid not null references biens(id) on delete restrict,
  acquereur_lead_id uuid references leads(id) on delete set null,
  vendeur_id       uuid references contacts(id) on delete set null,
  conseiller_id    uuid references membres(id) on delete set null,
  etape            etape_transaction not null default 'offre',
  prix_affiche     numeric(14,2) not null,
  prix_vente       numeric(14,2),
  taux_honoraires  numeric(5,2) not null default 2.5,
  remise_honoraires_pct numeric(5,2) not null default 0 check (remise_honoraires_pct between 0 and 100),
  honoraires_encaisses boolean not null default false,
  encaisse_le      date,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index on transactions (agence_id, etape);

create table offres (
  id             bigint generated always as identity primary key,
  transaction_id uuid not null references transactions(id) on delete cascade,
  date_offre     date not null default current_date,
  partie         text not null,          -- acquéreur, vendeur
  montant        numeric(14,2) not null,
  note           text,
  created_at     timestamptz not null default now()
);

create table taches (
  id            uuid primary key default gen_random_uuid(),
  agence_id     uuid not null references agences(id) on delete cascade,
  titre         text not null,
  type          text not null default 'Appel',
  membre_id     uuid references membres(id) on delete set null,
  echeance      date not null,
  heure         time,
  lead_id       uuid references leads(id) on delete cascade,
  bien_id       uuid references biens(id) on delete cascade,
  transaction_id uuid references transactions(id) on delete cascade,
  faite         boolean not null default false,
  auto          boolean not null default false,       -- créée par une automatisation
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index on taches (membre_id, faite, echeance);

-- ---------- Pilotage ----------
create table projets (
  id          uuid primary key default gen_random_uuid(),
  agence_id   uuid not null references agences(id) on delete cascade,
  nom         text not null,
  description text,
  debut       date,
  fin         date,
  budget      numeric(14,2) not null default 0,
  couleur     text default '#2F4A75',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create table projet_biens     (projet_id uuid references projets(id) on delete cascade, bien_id uuid references biens(id) on delete cascade, primary key (projet_id, bien_id));
create table projet_campagnes (projet_id uuid references projets(id) on delete cascade, campagne_id uuid references campagnes(id) on delete cascade, primary key (projet_id, campagne_id));

create table depenses (
  id          uuid primary key default gen_random_uuid(),
  agence_id   uuid not null references agences(id) on delete cascade,
  date_depense date not null default current_date,
  categorie   text not null,
  libelle     text not null,
  montant     numeric(14,2) not null check (montant >= 0),
  projet_id   uuid references projets(id) on delete set null,
  created_at  timestamptz not null default now()
);
create index on depenses (agence_id, date_depense desc);

create table planning_fonctions (
  id          uuid primary key default gen_random_uuid(),
  agence_id   uuid not null references agences(id) on delete cascade,
  projet_id   uuid not null references projets(id) on delete cascade,
  nom         text not null,
  debut       date not null,
  fin         date not null,
  membre_id   uuid references membres(id) on delete set null,
  avancement  int not null default 0 check (avancement between 0 and 100),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (fin >= debut)
);
create table planning_dependances (
  fonction_id uuid references planning_fonctions(id) on delete cascade,
  depend_de   uuid references planning_fonctions(id) on delete cascade,
  primary key (fonction_id, depend_de),
  check (fonction_id <> depend_de)
);

-- ---------- Promotion immobilière ----------
create table programmes (
  id          uuid primary key default gen_random_uuid(),
  agence_id   uuid not null references agences(id) on delete cascade,
  code        text not null check (code ~ '^[A-Z]{2,4}$'),
  nom         text not null,
  promoteur   text,
  ville       text,
  quartier    text,
  livraison   date,
  couleur     text default '#2F4A75',
  bilan       jsonb not null default '{}',   -- hypothèses du bilan promoteur
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (agence_id, code)
);

create table lots (
  id           uuid primary key default gen_random_uuid(),
  agence_id    uuid not null references agences(id) on delete cascade,
  programme_id uuid not null references programmes(id) on delete cascade,
  ref          text not null,                -- ex. JA-A203
  immeuble     text not null,
  etage        int not null,
  numero       int not null,
  typologie    text not null,
  surface      numeric(8,2) not null check (surface > 0),
  orientation  text,
  prix         numeric(14,2) not null check (prix >= 0),
  statut       statut_lot not null default 'libre',
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (programme_id, ref),
  unique (programme_id, immeuble, etage, numero)
);
create index on lots (programme_id, statut);

create table lot_options (
  id         uuid primary key default gen_random_uuid(),
  agence_id  uuid not null references agences(id) on delete cascade,
  lot_id     uuid not null references lots(id) on delete cascade,
  lead_id    uuid references leads(id) on delete set null,
  nom        text not null,
  expire_le  timestamptz not null,
  active     boolean not null default true,
  pose_par   uuid references membres(id) on delete set null,
  created_at timestamptz not null default now()
);
-- une seule option active par lot (anti double réservation)
create unique index lot_option_active_unique on lot_options (lot_id) where active;

-- Vente sur plan (réservation → contrat préliminaire → acte → livraison)
create table ventes_vefa (
  id             uuid primary key default gen_random_uuid(),
  agence_id      uuid not null references agences(id) on delete cascade,
  lot_id         uuid not null references lots(id) on delete restrict,
  contact_id     uuid not null references contacts(id) on delete restrict,
  lead_id        uuid references leads(id) on delete set null,
  prix           numeric(14,2) not null check (prix >= 0),
  remise_pct     numeric(5,2) not null default 0 check (remise_pct between 0 and 100),
  remise_validee_par uuid references membres(id) on delete set null,
  apport         numeric(14,2) not null default 0,
  date_reservation date not null default current_date,
  date_preliminaire date,
  date_acte      date,
  date_livraison date,
  pieces         jsonb not null default '{"cin":false,"descriptif":false,"garantie":false,"delai":false,"authentique":false}',
  annulee        boolean not null default false,
  annulee_le     date,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
-- un lot ne peut avoir qu'une vente en cours
create unique index vente_active_par_lot on ventes_vefa (lot_id) where not annulee;

create table stades_travaux (
  id           uuid primary key default gen_random_uuid(),
  agence_id    uuid not null references agences(id) on delete cascade,
  programme_id uuid not null references programmes(id) on delete cascade,
  code         text not null,          -- fondations, grosoeuvre, secondoeuvre, achevement
  nom          text not null,
  ordre        int not null,
  pct          numeric(5,2) not null check (pct > 0 and pct <= 100),
  prevu_le     date,
  atteint_le   date,
  pv_reference text,                   -- PV de constat / attestation de l'architecte
  atteste_par  uuid references membres(id) on delete set null,
  unique (programme_id, code),
  unique (programme_id, ordre)
);

create table appels_fonds (
  id         uuid primary key default gen_random_uuid(),
  agence_id  uuid not null references agences(id) on delete cascade,
  vente_id   uuid not null references ventes_vefa(id) on delete cascade,
  stade_code text not null,            -- reservation, fondations, …, acte
  montant    numeric(14,2) not null check (montant >= 0),
  emis_le    date not null default current_date,
  echeance   date not null,
  statut     statut_appel not null default 'emis',
  paye_le    date,
  relances   int not null default 0,
  derniere_relance date,
  created_at timestamptz not null default now(),
  unique (vente_id, stade_code)
);
create index on appels_fonds (agence_id, statut, echeance);

create table aides_logement (
  vente_id   uuid primary key references ventes_vefa(id) on delete cascade,
  agence_id  uuid not null references agences(id) on delete cascade,
  montant    numeric(14,2) not null,
  statut     statut_aide not null default 'a_deposer',
  updated_at timestamptz not null default now()
);

create table bareme_aide_logement (
  agence_id  uuid not null references agences(id) on delete cascade,
  prix_max   numeric(14,2) not null,
  montant    numeric(14,2) not null,
  primary key (agence_id, prix_max)
);

-- ---------- Juridique ----------
create table juridique_rubriques (
  id         uuid primary key default gen_random_uuid(),
  agence_id  uuid not null references agences(id) on delete cascade,
  type       text not null check (type in ('piece','clause')),
  titre      text not null,
  contenu    text,
  typologie  text,                      -- type de bien concerné
  created_at timestamptz not null default now()
);

-- ---------- Journaux ----------
create table journal_audit (
  id         bigint generated always as identity primary key,
  agence_id  uuid not null references agences(id) on delete cascade,
  membre_id  uuid references membres(id) on delete set null,
  action     text not null,
  table_cible text,
  objet_id   text,
  details    jsonb,
  created_at timestamptz not null default now()
);
create index on journal_audit (agence_id, created_at desc);

create table journal_ia (
  id         bigint generated always as identity primary key,
  agence_id  uuid not null references agences(id) on delete cascade,
  code       text not null check (code ~ '^A[0-9]{1,2}$'),   -- A1 … A12
  texte      text not null,
  lead_id    uuid references leads(id) on delete set null,
  created_at timestamptz not null default now()
);
create index on journal_ia (agence_id, created_at desc);

-- >>> 20261212000002_fonctions.sql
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

-- >>> 20261212000003_securite.sql
-- =====================================================================
-- RAMA OS — 3. Sécurité ligne à ligne (RLS)
-- Principe :
--   • chacun ne voit que les données de SON agence ;
--   • leads, messages, contacts, tâches : visibles par toute l'équipe
--     (les siens en tête dans l'interface), modifiables par la Direction
--     ou par le conseiller en charge ;
--   • finances, projets, planning, promotion, réglages : Direction seule
--     (super admin et super admin adjoint) ;
--   • le webhook WhatsApp écrit avec la clé de service (hors RLS).
-- =====================================================================

do $$
declare t text;
begin
  foreach t in array array['agences','equipes','membres','contacts','campagnes','biens','leads','lead_evenements',
    'messages','whatsapp_modeles','regles_distribution','transactions','offres','taches','projets','projet_biens',
    'projet_campagnes','depenses','planning_fonctions','planning_dependances','programmes','lots','lot_options',
    'ventes_vefa','stades_travaux','appels_fonds','aides_logement','bareme_aide_logement','juridique_rubriques',
    'journal_audit','journal_ia']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- ---------- Agence ----------
create policy agence_lecture on agences for select to authenticated using (id = (select public.mon_agence()));
create policy agence_maj     on agences for update to authenticated using (id = (select public.mon_agence()) and (select public.est_admin()));

-- ---------- Équipes et membres ----------
create policy equipes_lecture on equipes for select to authenticated using (agence_id = (select public.mon_agence()));
create policy equipes_ecriture on equipes for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

create policy membres_lecture on membres for select to authenticated using (agence_id = (select public.mon_agence()));
-- super admin : tous les membres ; adjoint : seulement les conseillers (le déclencheur bloque les rôles supérieurs)
create policy membres_ecriture on membres for all to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_super_admin()) or ((select public.est_admin()) and role = 'conseiller')))
  with check (agence_id = (select public.mon_agence()) and ((select public.est_super_admin()) or ((select public.est_admin()) and role = 'conseiller')));
-- chacun peut mettre à jour sa propre fiche (disponibilité…), sans changer son rôle (déclencheur)
create policy membres_soi on membres for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- ---------- Données partagées par toute l'équipe ----------
-- contacts, leads, messages, historique, tâches : lecture pour tous les membres de l'agence
create policy contacts_lecture on contacts for select to authenticated using (agence_id = (select public.mon_agence()));
create policy contacts_creation on contacts for insert to authenticated with check (agence_id = (select public.mon_agence()));
create policy contacts_maj on contacts for update to authenticated using (agence_id = (select public.mon_agence()));
create policy contacts_suppr on contacts for delete to authenticated using (agence_id = (select public.mon_agence()) and (select public.est_admin()));

create policy leads_lecture on leads for select to authenticated using (agence_id = (select public.mon_agence()));
create policy leads_creation on leads for insert to authenticated with check (agence_id = (select public.mon_agence()));
-- modification : Direction, conseiller en charge, ou lead libre (« Je le prends » — contrôlé par déclencheur)
create policy leads_maj on leads for update to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or conseiller_id = (select auth.uid()) or conseiller_id is null))
  with check (agence_id = (select public.mon_agence()));
create policy leads_suppr on leads for delete to authenticated using (agence_id = (select public.mon_agence()) and (select public.est_admin()));

create policy evts_lecture on lead_evenements for select to authenticated using (agence_id = (select public.mon_agence()));
create policy evts_creation on lead_evenements for insert to authenticated with check (agence_id = (select public.mon_agence()));

create policy messages_lecture on messages for select to authenticated using (agence_id = (select public.mon_agence()));
-- répondre : Direction ou conseiller en charge du lead (ou lead libre)
create policy messages_envoi on messages for insert to authenticated with check (
  agence_id = (select public.mon_agence()) and (
    (select public.est_admin()) or exists (select 1 from public.leads l where l.id = lead_id and (l.conseiller_id = (select auth.uid()) or l.conseiller_id is null))));

create policy taches_lecture on taches for select to authenticated using (agence_id = (select public.mon_agence()));
create policy taches_creation on taches for insert to authenticated with check (agence_id = (select public.mon_agence()));
create policy taches_maj on taches for update to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or membre_id = (select auth.uid())));
create policy taches_suppr on taches for delete to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or membre_id = (select auth.uid())));

-- biens et campagnes : lecture pour tous (rapprochement A6), écriture Direction
create policy biens_lecture on biens for select to authenticated using (agence_id = (select public.mon_agence()));
create policy biens_ecriture on biens for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));
create policy campagnes_lecture on campagnes for select to authenticated using (agence_id = (select public.mon_agence()));
create policy campagnes_ecriture on campagnes for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

-- modèles WhatsApp : lecture pour tous (envoi hors fenêtre de 24 h), écriture Direction
create policy wa_lecture on whatsapp_modeles for select to authenticated using (agence_id = (select public.mon_agence()));
create policy wa_ecriture on whatsapp_modeles for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

-- ventes de l'agence : lecture pour tous (page « Ventes & négociations »), écriture Direction ou conseiller en charge
create policy tx_lecture on transactions for select to authenticated using (agence_id = (select public.mon_agence()));
create policy tx_ecriture on transactions for all to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or conseiller_id = (select auth.uid())))
  with check (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or conseiller_id = (select auth.uid())));
create policy offres_lecture on offres for select to authenticated
  using (exists (select 1 from public.transactions t where t.id = transaction_id and t.agence_id = (select public.mon_agence())));
create policy offres_ecriture on offres for insert to authenticated
  with check (exists (select 1 from public.transactions t where t.id = transaction_id and t.agence_id = (select public.mon_agence())
    and ((select public.est_admin()) or t.conseiller_id = (select auth.uid()))));

-- ---------- Direction seule ----------
do $$
declare t text;
begin
  foreach t in array array['regles_distribution','projets','depenses','planning_fonctions','programmes','lots',
    'lot_options','ventes_vefa','stades_travaux','appels_fonds','aides_logement','bareme_aide_logement','juridique_rubriques']
  loop
    execute format($p$create policy %1$s_direction on public.%1$I for all to authenticated
      using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
      with check (agence_id = (select public.mon_agence()) and (select public.est_admin()))$p$, t);
  end loop;
end $$;

-- tables de liaison sans agence_id : contrôle par le projet / la fonction
create policy pb_direction on projet_biens for all to authenticated
  using (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()))
  with check (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()));
create policy pc_direction on projet_campagnes for all to authenticated
  using (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()))
  with check (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()));
create policy pd_direction on planning_dependances for all to authenticated
  using (exists (select 1 from public.planning_fonctions f where f.id = fonction_id and f.agence_id = (select public.mon_agence())) and (select public.est_admin()))
  with check (exists (select 1 from public.planning_fonctions f where f.id = fonction_id and f.agence_id = (select public.mon_agence())) and (select public.est_admin()));

-- ---------- Journaux : lecture Direction, écriture par les fonctions uniquement ----------
create policy audit_lecture on journal_audit for select to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()));
create policy ia_lecture on journal_ia for select to authenticated using (agence_id = (select public.mon_agence()));
create policy ia_creation on journal_ia for insert to authenticated with check (agence_id = (select public.mon_agence()));

-- aucun accès anonyme
revoke all on all tables in schema public from anon;

-- >>> 20261212000004_promotion_conseillers.sql
-- =====================================================================
-- RAMA OS — 4. Promotion immobilière ouverte aux conseillers
-- Les conseillers voient les programmes, les lots, les stades et les
-- appels de fonds ; ils peuvent poser une option, réserver un lot pour
-- un client (remise plafonnée au seuil de l'agence), compléter les
-- pièces, suivre l'aide au logement, annoter les lots et relancer leurs
-- acquéreurs. La création de programmes et de lots, les contrats,
-- l'attestation des stades, les encaissements et le bilan restent à la
-- Direction.
-- =====================================================================

alter table ventes_vefa add column if not exists conseiller_id uuid references membres(id) on delete set null;

-- ---------- Annotations sur les lots ----------
create table lot_notes (
  id         bigint generated always as identity primary key,
  agence_id  uuid not null references agences(id) on delete cascade,
  lot_id     uuid not null references lots(id) on delete cascade,
  auteur_id  uuid references membres(id) on delete set null,
  texte      text not null check (length(trim(texte)) > 0),
  created_at timestamptz not null default now()
);
create index on lot_notes (lot_id, created_at desc);
alter table lot_notes enable row level security;
create policy lot_notes_lecture on lot_notes for select to authenticated using (agence_id = (select public.mon_agence()));
create policy lot_notes_ajout on lot_notes for insert to authenticated
  with check (agence_id = (select public.mon_agence()) and auteur_id = (select auth.uid()));
create policy lot_notes_suppr on lot_notes for delete to authenticated
  using (agence_id = (select public.mon_agence()) and (auteur_id = (select auth.uid()) or (select public.est_admin())));

-- ---------- Lecture de la promotion par toute l'équipe ----------
create policy programmes_equipe on programmes   for select to authenticated using (agence_id = (select public.mon_agence()));
create policy lots_equipe       on lots         for select to authenticated using (agence_id = (select public.mon_agence()));
create policy stades_equipe     on stades_travaux for select to authenticated using (agence_id = (select public.mon_agence()));
create policy options_equipe    on lot_options  for select to authenticated using (agence_id = (select public.mon_agence()));
create policy ventes_equipe     on ventes_vefa  for select to authenticated using (agence_id = (select public.mon_agence()));
create policy appels_equipe     on appels_fonds for select to authenticated using (agence_id = (select public.mon_agence()));
create policy aides_equipe      on aides_logement for select to authenticated using (agence_id = (select public.mon_agence()));
create policy bareme_equipe     on bareme_aide_logement for select to authenticated using (agence_id = (select public.mon_agence()));

-- pièces du dossier : la Direction ou le conseiller qui a fait la réservation
create policy ventes_pieces_conseiller on ventes_vefa for update to authenticated
  using (agence_id = (select public.mon_agence()) and conseiller_id = (select auth.uid()))
  with check (agence_id = (select public.mon_agence()) and conseiller_id = (select auth.uid()));
-- un conseiller ne touche qu'aux pièces : prix, remise, dates et statut restent à la Direction
create or replace function public.controler_vente() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or public.est_admin() then return new; end if;
  if (new.prix, new.remise_pct, new.apport, new.lot_id, new.contact_id, new.annulee, new.date_preliminaire, new.date_acte, new.date_livraison, new.conseiller_id)
     is distinct from (old.prix, old.remise_pct, old.apport, old.lot_id, old.contact_id, old.annulee, old.date_preliminaire, old.date_acte, old.date_livraison, old.conseiller_id) then
    raise exception 'Seules les pièces du dossier peuvent être modifiées par un conseiller';
  end if;
  return new;
end $$;
create trigger trg_ventes_controle before update on public.ventes_vefa
  for each row execute function public.controler_vente();

-- suivi de l'aide au logement : Direction ou conseiller de la vente
create policy aides_suivi_conseiller on aides_logement for update to authenticated
  using (agence_id = (select public.mon_agence()) and exists (select 1 from public.ventes_vefa v where v.id = vente_id and v.conseiller_id = (select auth.uid())))
  with check (agence_id = (select public.mon_agence()));

-- ---------- Démarches : fonctions ouvertes aux membres actifs ----------
create or replace function public.poser_option(p_lot uuid, p_nom text, p_lead uuid default null, p_heures int default 48)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l public.lots; o uuid;
begin
  if public.mon_agence() is null then raise exception 'Accès refusé'; end if;
  if not public.est_admin() and p_heures > 48 then raise exception 'Option limitée à 48 h'; end if;
  perform public.liberer_options_expirees();
  select * into l from public.lots where id = p_lot for update;
  if l.id is null or l.agence_id <> public.mon_agence() then raise exception 'Lot introuvable'; end if;
  if l.statut <> 'libre' then raise exception 'Lot % déjà pris (%)', l.ref, l.statut; end if;
  insert into public.lot_options (agence_id, lot_id, lead_id, nom, expire_le, pose_par)
  values (l.agence_id, l.id, p_lead, p_nom, now() + make_interval(hours => p_heures), (select auth.uid()))
  returning id into o;
  update public.lots set statut = 'option' where id = l.id;
  return o;
end $$;

create or replace function public.lever_option(p_lot uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare o public.lot_options;
begin
  select * into o from public.lot_options where lot_id = p_lot and active for update;
  if o.id is null or o.agence_id <> public.mon_agence() then raise exception 'Aucune option active'; end if;
  if not public.est_admin() and o.pose_par is distinct from (select auth.uid()) then
    raise exception 'Seul le conseiller qui a posé l''option ou la Direction peut la lever';
  end if;
  update public.lot_options set active = false where id = o.id;
  update public.lots set statut = 'libre' where id = p_lot and statut = 'option';
end $$;

create or replace function public.reserver_lot(
  p_lot uuid, p_contact uuid, p_lead uuid default null, p_remise_pct numeric default 0,
  p_apport numeric default 0, p_demande_aide boolean default false)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l public.lots; o public.lot_options; v uuid; prix numeric; seuil numeric; aide numeric; pct_res numeric := 5; adm boolean := public.est_admin();
begin
  if public.mon_agence() is null then raise exception 'Accès refusé'; end if;
  perform public.liberer_options_expirees();
  select * into l from public.lots where id = p_lot for update;
  if l.id is null or l.agence_id <> public.mon_agence() then raise exception 'Lot introuvable'; end if;
  if l.statut not in ('libre','option') then raise exception 'Lot % déjà réservé', l.ref; end if;
  if l.statut = 'option' and not adm then
    select * into o from public.lot_options where lot_id = l.id and active;
    if o.pose_par is distinct from (select auth.uid()) then raise exception 'Lot en option pour un autre conseiller'; end if;
  end if;
  select seuil_remise_pct into seuil from public.agences where id = l.agence_id;
  if not adm and coalesce(p_remise_pct,0) > seuil then
    raise exception 'Remise limitée à % %% : au-delà, accord de la Direction nécessaire', seuil;
  end if;
  prix := round(l.prix * (1 - coalesce(p_remise_pct,0)/100) / 1000) * 1000;
  update public.lot_options set active = false where lot_id = l.id and active;
  insert into public.ventes_vefa (agence_id, lot_id, contact_id, lead_id, prix, remise_pct, remise_validee_par, apport, conseiller_id)
  values (l.agence_id, l.id, p_contact, p_lead, prix, coalesce(p_remise_pct,0),
          case when coalesce(p_remise_pct,0) > seuil then (select auth.uid()) end, coalesce(p_apport,0), (select auth.uid()))
  returning id into v;
  update public.lots set statut = 'reserve' where id = l.id;
  insert into public.appels_fonds (agence_id, vente_id, stade_code, montant, echeance, statut, paye_le)
  values (l.agence_id, v, 'reservation', round(prix * pct_res / 100), current_date, 'paye', current_date);
  if p_demande_aide then
    select b.montant into aide from public.bareme_aide_logement b
    where b.agence_id = l.agence_id and prix <= b.prix_max order by b.prix_max limit 1;
    if aide is not null then insert into public.aides_logement (vente_id, agence_id, montant) values (v, l.agence_id, aide); end if;
  end if;
  if p_lead is not null then
    insert into public.lead_evenements (agence_id, lead_id, auteur_id, type, texte)
    values (l.agence_id, p_lead, (select auth.uid()), 'reservation', format('Réservation du lot %s à %s DH', l.ref, prix));
  end if;
  return v;
end $$;

-- Relancer un appel de fonds : Direction ou conseiller de la vente
create or replace function public.relancer_appel(p_appel uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare a public.appels_fonds; cons uuid; n int;
begin
  select * into a from public.appels_fonds where id = p_appel for update;
  if a.id is null or a.agence_id <> public.mon_agence() then raise exception 'Appel introuvable'; end if;
  if a.statut <> 'emis' then raise exception 'Cet appel n''est plus en attente'; end if;
  select conseiller_id into cons from public.ventes_vefa where id = a.vente_id;
  if not public.est_admin() and cons is distinct from (select auth.uid()) then raise exception 'Relance réservée au conseiller de la vente ou à la Direction'; end if;
  update public.appels_fonds set relances = relances + 1, derniere_relance = current_date where id = a.id returning relances into n;
  return n;
end $$;

revoke execute on function public.lever_option(uuid), public.relancer_appel(uuid), public.controler_vente() from public, anon;
grant execute on function public.lever_option(uuid), public.relancer_appel(uuid) to authenticated;
revoke execute on function public.poser_option(uuid,text,uuid,int), public.reserver_lot(uuid,uuid,uuid,numeric,numeric,boolean) from public, anon;
grant execute on function public.poser_option(uuid,text,uuid,int), public.reserver_lot(uuid,uuid,uuid,numeric,numeric,boolean) to authenticated;

-- >>> 20261212000005_programme_direction.sql
-- (Relançable sans erreur : ne recrée pas ce qui existe déjà.)
-- =====================================================================
-- RAMA OS — 5. Programme de la Direction visible par l'équipe
-- Les conseillers consultent les projets et les fonctions du planning
-- (sans pouvoir les modifier) et annotent chaque fonction ou tâche de
-- la Direction. Le super admin lit et répond ; les nouvelles
-- annotations sont marquées « non lues » jusqu'à sa lecture.
-- =====================================================================
drop policy if exists projets_equipe on projets;
create policy projets_equipe  on projets            for select to authenticated using (agence_id = (select public.mon_agence()));
drop policy if exists planning_equipe on planning_fonctions;
create policy planning_equipe on planning_fonctions for select to authenticated using (agence_id = (select public.mon_agence()));
drop policy if exists dependances_equipe on planning_dependances;
create policy dependances_equipe on planning_dependances for select to authenticated
  using (exists (select 1 from public.planning_fonctions f where f.id = fonction_id and f.agence_id = (select public.mon_agence())));

create table if not exists programme_notes (
  id          bigint generated always as identity primary key,
  agence_id   uuid not null references agences(id) on delete cascade,
  fonction_id uuid references planning_fonctions(id) on delete cascade,
  tache_id    uuid references taches(id) on delete cascade,
  auteur_id   uuid references membres(id) on delete set null,
  texte       text not null check (length(trim(texte)) > 0),
  de_la_direction boolean not null default false,
  lue_par_direction boolean not null default false,
  created_at  timestamptz not null default now(),
  check ((fonction_id is not null) <> (tache_id is not null))
);
create index if not exists programme_notes_suivi on programme_notes (agence_id, lue_par_direction, created_at desc);
alter table programme_notes enable row level security;
drop policy if exists pnotes_lecture on programme_notes;
create policy pnotes_lecture on programme_notes for select to authenticated using (agence_id = (select public.mon_agence()));
drop policy if exists pnotes_ajout on programme_notes;
create policy pnotes_ajout on programme_notes for insert to authenticated
  with check (agence_id = (select public.mon_agence()) and auteur_id = (select auth.uid())
              and de_la_direction = (select public.est_admin()) and lue_par_direction = (select public.est_admin()));
drop policy if exists pnotes_lu on programme_notes;
create policy pnotes_lu on programme_notes for update to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

-- >>> 20261212000006_resultat_taches.sql
-- =====================================================================
-- RAMA OS — 6. Résultat des tâches pour la Direction
-- Un conseiller accepte (termine) sa tâche en notant le résultat ; la
-- Direction le voit comme « nouveau » jusqu'à sa lecture.
-- Relançable sans erreur.
-- =====================================================================
alter table taches add column if not exists faite_le        timestamptz;
alter table taches add column if not exists resultat        text;
alter table taches add column if not exists resultat_par    uuid references membres(id) on delete set null;
alter table taches add column if not exists resultat_le     timestamptz;
alter table taches add column if not exists resultat_lu     boolean not null default false;

-- Accepter une tâche : résultat obligatoire, réservé au responsable de la tâche ou à la Direction
create or replace function public.accepter_tache(p_tache uuid, p_resultat text) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.taches;
begin
  select * into t from public.taches where id = p_tache for update;
  if t.id is null or t.agence_id <> public.mon_agence() then raise exception 'Tâche introuvable'; end if;
  if not public.est_admin() and t.membre_id is distinct from (select auth.uid()) then raise exception 'Seul le responsable de la tâche peut l''accepter'; end if;
  if coalesce(trim(p_resultat), '') = '' then raise exception 'Le résultat est obligatoire'; end if;
  update public.taches set faite = true, faite_le = now(), resultat = trim(p_resultat),
    resultat_par = (select auth.uid()), resultat_le = now(), resultat_lu = public.est_admin()
  where id = t.id;
  if t.lead_id is not null then
    insert into public.lead_evenements (agence_id, lead_id, auteur_id, type, texte)
    values (t.agence_id, t.lead_id, (select auth.uid()), 'tache', format('Tâche « %s » faite : %s', t.titre, trim(p_resultat)));
  end if;
end $$;

-- La Direction marque les résultats comme lus
create or replace function public.marquer_resultats_lus() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  update public.taches set resultat_lu = true where agence_id = public.mon_agence() and resultat is not null and not resultat_lu;
  get diagnostics n = row_count; return n;
end $$;

revoke execute on function public.accepter_tache(uuid,text), public.marquer_resultats_lus() from public, anon;
grant execute on function public.accepter_tache(uuid,text), public.marquer_resultats_lus() to authenticated;

create or replace view public.v_resultats_a_lire with (security_invoker = true) as
select t.id, t.titre, t.resultat, t.resultat_le, m.nom as conseiller, t.lead_id
from public.taches t left join public.membres m on m.id = t.resultat_par
where t.resultat is not null and not t.resultat_lu;

-- >>> 20261215000007_catalogue_assistant.sql
-- =====================================================================
-- RAMA OS — 7. Catalogue public pour l'assistant LLM
-- Deux vues ne contenant QUE des informations publiables : biens en
-- commercialisation et lots libres (aucun nom d'acquéreur, aucune marge,
-- aucun propriétaire). Le serveur de l'assistant les lit avec la clé de
-- service ; les membres connectés les voient selon leur agence (RLS).
-- Relançable sans erreur.
-- =====================================================================
create or replace view public.catalogue_biens with (security_invoker = true) as
select b.agence_id, b.ref, b.titre, b.type, b.operation, b.ville, b.quartier, b.prix, b.surface, b.chambres,
       b.statut, left(coalesce(b.description, ''), 600) as description
from public.biens b
where b.statut in ('En ligne', 'Avant-première', 'Sous offre');

create or replace view public.catalogue_lots with (security_invoker = true) as
select l.agence_id, l.ref, p.nom as programme, p.ville, p.quartier, p.livraison, l.immeuble, l.etage, l.typologie,
       l.surface, l.orientation, l.prix,
       (select b.montant from public.bareme_aide_logement b where b.agence_id = l.agence_id and l.prix <= b.prix_max order by b.prix_max limit 1) as aide_logement
from public.lots l join public.programmes p on p.id = l.programme_id
where l.statut = 'libre';

revoke all on public.catalogue_biens, public.catalogue_lots from anon;
grant select on public.catalogue_biens, public.catalogue_lots to authenticated, service_role;
