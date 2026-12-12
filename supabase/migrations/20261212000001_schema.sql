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
