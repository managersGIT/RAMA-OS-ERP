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
