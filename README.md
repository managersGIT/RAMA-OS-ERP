# Plateforme agence immobilière — version de test

Une page (`index.html`) et des fonctions serveur Vercel (`api/`) :

| Fichier | Rôle |
|---|---|
| `index.html` | Plateforme : boîte de réception, leads, biens, ventes, agenda, marketing, équipes, cockpit, qualité, juridique, automatisations, accès. Données de test enregistrées dans le navigateur (Supabase à l'étape 3). |
| `api/ia.js` | Appelle Claude pour : tri des messages, assistant WhatsApp, suggestion de réponse, annonces, comptes rendus, négociation, rapport hebdomadaire. |
| `api/_prompts.js` | Consignes données au modèle (à ajuster ici). |
| `api/sante.js` | Indique à la page si l'IA est configurée. |
| `api/whatsapp.js` | Webhook de l'API WhatsApp Business (vérification + réception, journalisée). |
| `dev.js` | Serveur de test local. |

## Tester sur votre ordinateur
1. Installez Node.js 18 ou plus.
2. Copiez `.env.example` en `.env` et collez votre clé `ANTHROPIC_API_KEY`.
3. `node dev.js`, puis ouvrez http://localhost:3800 (super admin : SF, espace Admin ; compte de test « team » : espace conseillers).
Sans clé, la plateforme fonctionne en mode local (règles simulées).

## Déployer sur Vercel
1. Vercel > Add New > Project > importer ce dépôt (aucun framework, aucune commande de build).
2. Settings > Environment Variables : `ANTHROPIC_API_KEY`, `APP_ACCESS_KEY` (recommandé), puis redéployer.
3. Ouvrez l'adresse, menu Automatisations IA : saisissez la clé d'accès, puis « Tester le tri ».

## Étapes suivantes
- Étape 3 : Supabase (base partagée, vrais comptes, droits par rôle).
- Étape 4 : WhatsApp Cloud API (numéro de test Meta, webhook `/api/whatsapp`, envoi des réponses validées).

## WhatsApp (v7)

- Menu **WhatsApp** (Direction) : suivi des fenêtres de 24 h, liens wa.me par bien et par campagne, modèles approuvés, état du raccordement, circuit d'une demande.
- `api/whatsapp.js` : webhook Meta (vérification + réception ; extrait le nom du contact, l'annonce Click-to-WhatsApp, la référence de bien, et classe le message avec Claude si la clé est présente).
- `api/wa_send.js` : envoi d'un message libre ou d'un modèle par la Cloud API (variables `WHATSAPP_TOKEN`, `WHATSAPP_PHONE_ID`, `WHATSAPP_DISPLAY_NUMBER`).
- Étape suivante : Supabase, pour enregistrer les messages reçus par le serveur et les afficher sur tous les postes.

## Assistant IA (v16)

- **Copilote de l'équipe** : bouton « ✦ Assistant » en bas à droite de la plateforme. Il cherche dans les leads, les biens et les lots, résume un dossier, liste les relances et les appels de fonds en retard, et **propose** des actions (tâche, attribution, message) que l'utilisateur valide d'un clic.
- **Assistant clients** : page `/client` (fichier `client.html`), à relier depuis le site, les annonces et WhatsApp. Il ne voit que le catalogue public (biens en commercialisation, lots libres), qualifie le besoin, propose des biens réellement disponibles et une visite, enregistre la demande avec l'accord du client, et transfère à un conseiller.
- `api/assistant.js` : boucle d'outils Claude (6 étapes max). `api/_outils.js` : les outils et leurs limites. Sans Supabase, les données viennent du navigateur (démo) ; avec `SUPABASE_URL` + `SUPABASE_SERVICE_ROLE_KEY`, elles viennent des vues `catalogue_biens` / `catalogue_lots` (migration 7) et les demandes sont enregistrées dans `contacts` / `leads`.
- `api/transcrire.js` : transcription des notes vocales (OpenAI, `OPENAI_API_KEY`).
- Sans clé (ou dans l'aperçu Claude), l'assistant répond en **mode démo local** (règles simples) pour pouvoir tester l'interface.

## Page publique des projets neufs (v17–v18)

- **v18 : la page publique est la page d'accueil** (`/`). Les accès « Espace Admin » et « Espace conseillers » sont deux boutons en haut à droite ; le formulaire de connexion ne s'ouvre qu'au clic (ou avec `/?espace=admin` / `/?espace=collab`). Après déconnexion, on revient à la page publique.
- La page est rédigée dans `projets.html` puis intégrée dans `index.html` (isolée dans un shadow DOM) par `python3 outils/construire_page_publique.py` : relancer ce script après toute modification de `projets.html`.
- Sans serveur (aperçu, démo), la page affiche les programmes de la Grille des lots de la plateforme et l'assistant répond en local ; un numéro de téléphone laissé dans le chat crée un lead « Site web » dans la boîte de réception.

- **`/projets`** (fichier `projets.html`) : programmes en commercialisation, répartition des lots par typologie, grille immeuble / étage (disponible, en option, vendu), fiche de chaque lot disponible, filtres (ville, typologie, budget, aide au logement) et assistant client intégré qui renseigne et transmet à un conseiller.
- Données : `GET /api/catalogue` (public, sans donnée personnelle ; prix des lots vendus masqué). Tant qu'aucun programme n'est publié, la page affiche des programmes de démonstration, signalés comme tels.
- Publication : dans la plateforme, Grille des lots › **Publier sur le site** (`POST /api/publier`, protégé par `APP_ACCESS_KEY`).
- Demandes des clients : Boîte de réception › **Demandes du site** (`GET /api/demandes`) importe les demandes enregistrées par l'assistant et les attribue selon les règles.
- Intégration au site WordPress : lien de menu vers `https://rama-os-erp.vercel.app/projets`, ou intégration dans une page avec
  `<iframe src="https://rama-os-erp.vercel.app/projets?embed=1" style="width:100%;height:1600px;border:0" title="Projets neufs RAMA"></iframe>`
  (`?embed=1` masque l'en-tête et le pied de page ; `#AM` ouvre directement un programme).
- L'assistant public est limité à 25 messages par 10 minutes et par adresse, et à 40 messages par conversation.

## Fonctions IA dans la plateforme (v19)

Chaque fonction utilise Claude (`ANTHROPIC_API_KEY`) ou OpenAI (`OPENAI_API_KEY`) quand la clé est configurée. Sinon, une version locale simplifiée prend le relais, signalée « mode local ». L'IA propose ; rien n'est appliqué ni envoyé sans validation humaine.

| Page | Fonction | Tâche serveur |
|---|---|---|
| Fiche lead | ✦ Compte rendu d'appel ou de visite → mise à jour de la fiche + tâche | `fiche_lead` |
| Fiche lead, Grille des lots, VEFA | ✦ Relances : prospect silencieux, option qui expire, lot qui se libère, appel de fonds en retard | `relance` |
| Grille des lots (lot réservé) | ✦ Contrôle du dossier à partir des pièces (PDF, photos) | `controle_dossier` (fichiers joints) |
| Juridique › Relecture de contrat | ✦ Mentions obligatoires et clauses à examiner (VEFA, mandat, compromis, bail), export Word | `relecture_contrat` (fichiers joints) |
| Grille des lots (programme) | ✦ Description publique, annonces portails FR et AR | `annonce_programme` |
| Cockpit de pilotage | ✦ Note hebdomadaire de la Direction, export Word | `rapport` |
| Bilan promoteur | ✦ Lecture du bilan (sensibilités, prix minimum, retard) | `bilan_commente` |
| Planning | ✦ Proposer un planning à partir d'une description, import dans le Gantt | `plan_gantt` |
| CRM 360 | ✦ Recherche en langage naturel | `recherche_crm` |
| Tous les champs de texte | 🎤 Dicter (OpenAI ; sinon dictée du navigateur Chrome / Edge) | `/api/transcrire` |
| Webhook WhatsApp | Notes vocales des clients transcrites et classées ; messages enregistrés dans Supabase, importés par « Demandes du site & WhatsApp » | `/api/whatsapp` |

Limite d'usage : `IA_QUOTA_JOUR` (400 demandes par jour et par adresse par défaut).

## Page d'accueil mise à jour automatiquement (v19.1)

- Chaque programme a une case **« Afficher sur la page d'accueil »** (fiche programme, Grille des lots). Cochée par défaut pour un nouveau programme ; décochée pour les deux programmes de démonstration (Jardins d'Anfa, Al Amal).
- Quand la Direction (compte S.F) enregistre un programme ou un lot, ou change le statut d'un lot, la plateforme publie d'elle-même vers Supabase (`POST /api/publier`, liste complète) environ 2,5 s plus tard. Un programme décoché est retiré de la page d'accueil (`bilan.en_ligne = false`) sans être supprimé de la base.
- Conditions : `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` et `APP_ACCESS_KEY` dans Vercel, et la même clé saisie une fois dans **Automatisations IA** (champ « Clé d'accès de l'application ») ou directement à côté du bouton « Publier sur le site » de la Grille des lots, sur le poste de la Direction. L'état s'affiche à côté du bouton « Publier sur le site » (qui reste disponible pour forcer une publication).
- Seul le compte super admin publie automatiquement, pour éviter qu'un autre poste (dont les données sont encore locales) écrase le catalogue en ligne.
- Le catalogue public est mis en cache 15 s : un changement apparaît chez les visiteurs en moins d'une minute.

## Brochures PDF (v19.3)

- **Espace Admin › Grille des lots › 📄 Brochures PDF** : envoyer un PDF (50 Mo maximum), le rattacher à un programme ou le laisser en « brochure générale », renommer, supprimer, et **importer en un clic les brochures publiées sur rama-advisory.com** (Jasmine Park, Saray, 17 Zaer Park, Edenia Villas ; une autre adresse `rama-advisory.com/wp-content/uploads/…pdf` peut être ajoutée).
- **Page d'accueil** : section « Brochures » (couverture de chaque PDF, boutons Feuilleter et Télécharger) ; visionneuse page par page (flèches, clavier, glissement du doigt sur mobile, zoom) avec « ⬇ Télécharger le PDF ». Une brochure rattachée à un programme apparaît aussi dans la fiche de ce programme.
- Stockage : bucket public `brochures` de Supabase Storage, créé automatiquement au premier envoi ; la liste est le fichier `_index.json` du bucket. Aucune migration SQL. API : `/api/brochures` (lecture publique ; écriture protégée par `APP_ACCESS_KEY`).
- Le navigateur envoie le PDF directement à Supabase par une URL signée (pas de limite de taille Vercel) ; en secours, les fichiers de moins de 3 Mo passent par le serveur.
- Visionneuse : pdf.js 3.11.174 hébergé dans `vendor/pdfjs` (licence Apache 2.0, voir `vendor/pdfjs/LICENSE`).
