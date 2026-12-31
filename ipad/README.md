# Life OS sur iPad

Le tableau de bord fonctionne sans compte Google ni clé OpenAI. Il utilise le même [fichier HTML](../index.html) que la version web, embarqué dans l’app. Conserve la structure du dépôt.

## Lancer l’app

1. Sur un Mac avec Xcode, ouvre `LifeOS.xcodeproj`. Choisis la cible **LifeOS** et un simulateur iPad sous iPadOS 16.4 ou ultérieur. Lance avec **⌘R**.
2. Pour un iPad physique, copie `Local.xcconfig.example` dans `Local.xcconfig`, à côté du projet. Remplace `org.example.LifeOS2027` par ton identifiant unique. Dans **Signing & Capabilities**, choisis ton équipe Apple et conserve la signature automatique. Une valeur saisie directement dans Xcode prend le dessus sur le fichier.
3. Branche et déverrouille l’iPad, accepte le jumelage et active le mode développeur si demandé. Sélectionne l’iPad dans Xcode et fais **⌘R**. Garde le même identifiant lors des mises à jour pour retrouver tes données.

Pour renouveler l’installation, tu peux aussi exécuter `python3 "Installer sur mon iPad.command"` depuis ce dossier. Le script utilise Xcode et `devicectl`, demande confirmation et attend un seul iPad jumelé. L’option `--check` vérifie les réglages et la connexion sans installer.

## Parler à Nova

Dans **Nova → Voix et connexions**, active **Veille sur l’iPad** et accorde les autorisations du micro et de reconnaissance vocale. Laisse Life OS au premier plan, écran déverrouillé. Dis « Salut Nova, quelles sont mes priorités ? ». La détection utilise la reconnaissance française locale d’Apple. Si elle est indisponible, utilise le clavier ou le micro.

Le mot d’appel ne vérifie pas ton identité. Une commande claire peut modifier immédiatement le planning, le journal ou le budget. Dis « Annule » pour revenir sur la dernière modification. Désactive la veille en présence d’autres personnes si nécessaire.

## OpenAI en option

Dans **Voix et connexions → IA en ligne → Saisir une clé personnelle**, enregistre ta propre clé API sur l’iPad. Son utilisation peut être facturée. L’app utilise `gpt-transcribe` pour la dictée français / darija, `gpt-4.1-mini` pour la conversation et `gpt-realtime-2.1-mini` pour la voix générée par IA. Les réponses restent lisibles si la synthèse est indisponible.

La veille reste locale. Quand les fonctions OpenAI sont actives, l’app transmet l’audio de la demande après l’appel ou l’ouverture du micro, le texte des questions libres et leur contexte récent, ainsi que le texte à lire, y compris les extraits privés demandés. Le partage du planning et des projets se règle séparément. Évite de dicter des secrets.

## Gmail en option

1. Active l’API Gmail dans ton projet Google Cloud. Configure l’écran de consentement avec les autorisations `gmail.readonly` et `gmail.send`. En mode test, ajoute ton adresse aux utilisateurs de test.
2. Crée un client OAuth **iOS** associé à l’identifiant exact de ton app. Dans `Local.xcconfig`, décommente les trois lignes Google. Affecte à `LIFEOS_GOOGLE_PREFIX` la partie de l’ID client qui précède `.apps.googleusercontent.com`. Le projet construit l’ID complet et le schéma de retour inversé. Aucun secret client n’est nécessaire.
3. Recompile, puis choisis **Nova → Voix et connexions → Connecter Gmail**. Si « Client non configuré » apparaît, vérifie le préfixe et les trois lignes Google. L’envoi demande une confirmation tactile dans l’app. La déconnexion retire les jetons locaux. Tu peux aussi révoquer l’autorisation dans ton compte Google.

## Données et diffusion

Life OS conserve ses données sur chaque appareil, sans synchronisation automatique. Exporte une sauvegarde avant de supprimer l’app et garde ce fichier privé. La clé OpenAI et les jetons Gmail sont dans le trousseau de l’iPad. Ne publie ni configuration locale, ni clé, ni export personnel. Pour distribuer un service à plusieurs personnes, place tes propres identifiants de service sur ton serveur et vérifie les exigences de consentement Google.
