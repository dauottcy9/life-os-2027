# Life OS 2027

[English](#english) · [Français](#français) · [MIT](LICENSE)

Plan your day, track projects and manage your budget in a single HTML file. Works offline on your computer.

Organise ta journée, suis tes projets et gère ton budget dans un seul fichier HTML. Utilise-le hors ligne sur ton ordinateur.

**[Download Life OS · Télécharger Life OS](https://github.com/yyovdisiz-droid/life-os-2027/releases/latest/download/Life-OS-2027.html)** · [Source code · Projet complet](https://github.com/yyovdisiz-droid/life-os-2027/archive/refs/heads/main.zip) · [Mac](mac/README.md) · [iPad](ipad/README.md)

![Life OS 2027 · Daily dashboard / Tableau de bord du jour](docs/accueil.jpg)

## English

### Get started

1. Download **Life-OS-2027.html** and open it in your browser. If you downloaded the ZIP, extract it and open **index.html**.
2. Select **English** next to the globe. Enter your first name and click **Start**, or choose **Explore the demo** to see 61 days of fictional activity. **Exit demo** brings you back to your own profile.
3. In **Today**, type “Meeting tomorrow at 2:30 pm”. Check the preview and add the meeting. Open **Nova** to make changes directly.

The interface supports English, French, Moroccan Darija, Spanish and Italian. Demo entries are written in French. Switching languages keeps your entries in their original language.

### What you can do

- See today’s priorities, review the week and link tasks to projects.
- Track workouts, meals, water, sleep, supplements, reading and habits.
- Keep a journal, set goals, plan time with people you care about and track spending in euros.

**Nova** understands local text commands in French and Moroccan Darija. Try “Où en est le projet Atlas ?” in the demo to check project progress. “Ajoute une tâche, publier cette vidéo demain à 18 h” schedules a task for 6 pm tomorrow. Type “Annule” to undo the last change within ten minutes, while the app stays open and the entries are unchanged.

The [iPad app](ipad/README.md) adds hands-free activation with “Salut Nova” while Life OS is on screen. Anyone within microphone range can issue commands. Optional OpenAI features use your own API key and may incur charges. Gmail requires your own OAuth client and a tap to send.

### Your data

Each browser and app saves its own data locally. Before moving the file, clearing browser data or switching devices, use **Settings → Download a backup**. Keep the JSON private. **Load a backup** replaces the data in the current profile only after confirmation and a successful save. You can download the current backup directly from the confirmation dialog. Profile-only backups are accepted; unknown format versions are rejected. If storage fails, export unsaved edits before closing the page and retry when possible.

Optional browser dictation may send audio to the browser’s speech provider. On iPad, wake word detection stays local. When enabled, OpenAI receives your spoken requests after activation, free-form questions with recent context and the text to read aloud, including private excerpts you request.

## Français

### Démarrer

1. Télécharge **Life-OS-2027.html** et ouvre-le dans ton navigateur. Si tu as téléchargé le ZIP, décompresse-le et ouvre **index.html**.
2. Choisis **Français** à côté du globe. Saisis ton prénom et clique sur **Commencer**, ou clique sur **Explorer la démo** pour découvrir 61 jours de données fictives. **Quitter la démo** te ramène à ton profil.
3. Dans **Aujourd’hui**, écris « Réunion demain à 14 h 30 ». Vérifie l’aperçu, puis ajoute la réunion. Pour une modification directe, ouvre **Nova**.

L’interface est disponible en anglais, français, darija marocaine, espagnol et italien. Les exemples sont rédigés en français. Quand tu changes de langue, tes textes restent dans leur langue d’origine.

### Au quotidien

- Consulte tes priorités, fais le bilan de ta semaine et relie tes tâches à tes projets.
- Suis tes séances, tes repas, ton hydratation, ton sommeil, tes compléments, tes lectures et tes habitudes.
- Tiens ton journal, fixe tes objectifs, prévois du temps avec tes proches et suis tes dépenses en euros.

**Nova** comprend les commandes écrites en français et en darija marocaine. Dans la démo, essaie « Où en est le projet Atlas ? ». Pour planifier une publication, écris « Ajoute une tâche, publier cette vidéo demain à 18 h ». Écris « Annule » pour revenir sur la dernière modification dans les dix minutes, tant que l’app reste ouverte et que les données concernées n’ont pas changé.

Sur [iPad](ipad/README.md), dis « Salut Nova » quand Life OS est à l’écran. Toute personne à portée du micro peut donner une commande. Les fonctions OpenAI facultatives utilisent ta clé API et peuvent entraîner des frais. Gmail nécessite ton propre client OAuth et une confirmation tactile pour l’envoi.

### Tes données

Chaque navigateur et chaque application conserve ses données localement. Avant de déplacer le fichier, de vider les données du navigateur ou de changer d’appareil, utilise **Réglages → Télécharger une sauvegarde**. Garde le JSON en lieu sûr. **Restaurer une sauvegarde** remplace les données du profil ouvert uniquement après confirmation et enregistrement réussi. Tu peux télécharger la sauvegarde actuelle dans la fenêtre de confirmation. Les sauvegardes de profil sans activités sont acceptées ; les versions inconnues sont refusées. Si le stockage échoue, exporte tes modifications avant de fermer la page et réessaie lorsque c’est possible.

La dictée facultative du navigateur peut transmettre l’audio à son fournisseur vocal. Sur iPad, la détection du mot d’appel reste locale. Lorsque les fonctions OpenAI sont activées, le service reçoit les demandes vocales après activation, les questions libres avec leur contexte récent et le texte à lire, y compris les extraits privés demandés.

<details>
<summary>Project view · Aperçu des projets</summary>

![Life OS 2027 · Projects / Projets](docs/projets.jpg)

</details>

## Customization · Personnalisation

Make a copy of **index.html** and edit it locally, or ask ChatGPT or Claude to adapt it. Try “I get home at 7 pm. Add three 20-minute workouts each week and a Sunday review. Keep all five languages and offline support.” Keep backups and API keys private.

Fais une copie de **index.html** et ouvre-la dans ton éditeur, ou demande à ChatGPT ou Claude de l’adapter. Essaie « Je rentre à 19 h. Ajoute trois séances de vingt minutes par semaine et un bilan le dimanche. Garde les cinq langues et le fonctionnement hors ligne. » Conserve tes sauvegardes et tes clés API pour toi.

All three versions share **index.html**. Run the tests with Node.js 20 or later from the project root.

Les trois versions partagent **index.html**. Pour lancer les tests, utilise Node.js 20 ou plus récent depuis la racine du projet.

```bash
node --test tests/*.test.cjs
```

## License and credits · Licence et crédits

The [MIT License](LICENSE) covers original contributions to this edition, including the multilingual interface changes, project tracking, weekly review, demo, Nova and the Mac and iPad apps. The original Life OS 2027 HTML was supplied without an explicit software license. This MIT grant excludes the pre-existing code and third-party assets.

La [licence MIT](LICENSE) couvre les contributions originales de cette édition, notamment l’adaptation multilingue, le suivi des projets, le bilan hebdomadaire, la démo, Nova et les applications Mac et iPad. Le HTML Life OS 2027 d’origine a été fourni sans licence logicielle explicite. Le code préexistant et les ressources tierces restent en dehors de cette licence.

- Photo · [Jeferson Argueta, Unsplash](https://unsplash.com/photos/IE_AugDQfI4)
- Muscle illustrations · Dessins musculaires · [react-native-body-highlighter](https://github.com/HichamELBSI/react-native-body-highlighter), © 2022 ELABBASSI Hicham, [MIT](docs/licenses/muscles-MIT.txt)
- Fonts · Polices · [Archivo](docs/licenses/Archivo-OFL.txt), [Newsreader](docs/licenses/Newsreader-OFL.txt), SIL Open Font License 1.1
