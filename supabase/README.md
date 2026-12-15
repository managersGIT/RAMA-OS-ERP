# Base de données Supabase — RAMA OS

**Le plus simple :** coller `installation_complete.sql` dans Supabase › SQL Editor › New query, cliquer sur Run, puis faire de même avec `seed.sql`.

Détail des sept migrations (même contenu, à exécuter dans l'ordre si vous utilisez `supabase db push`) :

1. `migrations/20261212000001_schema.sql` — 31 tables : agence, équipes, membres, CRM (contacts, leads, historique, messages WhatsApp, modèles), biens, campagnes, règles de distribution, ventes et offres, tâches, projets, dépenses, planning (Gantt et dépendances PERT), promotion (programmes, lots, options, ventes VEFA, stades de travaux, appels de fonds, aide au logement, barème), juridique, journaux d'audit et IA.
2. `migrations/20261212000002_fonctions.sql` — règles métier garanties par la base : option de 48 h et réservation avec verrou (pas de double réservation), contrat préliminaire impossible sans les pièces obligatoires, appel de fonds impossible sans stade attesté par PV, annulation de vente, stades et barème créés automatiquement, journal d'audit, contrôle des rôles (seul le super admin nomme un adjoint ; un conseiller ne peut que « prendre » un lead libre).
3. `migrations/20261212000003_securite.sql` — sécurité ligne à ligne : chaque membre ne voit que son agence ; leads, messages, contacts et tâches visibles par toute l'équipe ; finances, projets, planning, promotion et règles réservés à la Direction ; aucun accès anonyme.
4. `migrations/20261212000004_promotion_conseillers.sql` — la promotion ouverte aux conseillers : lecture des programmes, lots, stades et appels ; option de 48 h, réservation (remise plafonnée au seuil), pièces du dossier, suivi de l'aide au logement, annotations sur les lots (table `lot_notes`), relance de leurs acquéreurs. Création de programmes et de lots, contrats, stades, encaissements et bilan restent à la Direction.
5. `migrations/20261212000005_programme_direction.sql` — le programme de la Direction visible par l'équipe : projets et fonctions du planning en lecture seule, annotations des conseillers sur chaque fonction ou tâche (table `programme_notes`), marquées non lues jusqu'à la lecture du super admin.
6. `migrations/20261212000006_resultat_taches.sql` — « Accepter la tâche » : le conseiller termine sa tâche en notant un résultat obligatoire, transmis à la Direction (non lu jusqu'à lecture).
7. `migrations/20261215000007_catalogue_assistant.sql` — vues `catalogue_biens` et `catalogue_lots` : uniquement les informations publiables, lues par l'assistant IA.

Puis `seed.sql` : crée l'agence RAMA Immo Stratégie, ses équipes et les modèles WhatsApp, et rattache le super admin. Créez d'abord son compte dans Authentication › Users ; le script le retrouve tout seul (ou indiquez son e-mail dans v_email). Il peut être relancé sans risque.

Testé sur PostgreSQL 16 avec un environnement qui reproduit les rôles Supabase : double option et double réservation refusées, contrat préliminaire sans pièces refusé, appel de fonds sans PV refusé, conseiller sans accès à la promotion ni aux dépenses, réattribution réservée à la Direction, isolation entre agences, accès anonyme refusé.
