<div align="center">
  <img src="Resources/Katchik.png" width="112" alt="Logo de Katchik" />
  <h1>Katchik</h1>
  <p><strong>Capture d’écran, annotations et vidéos sur macOS.</strong></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-302b32?logo=apple&logoColor=white" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Swift-5.9%2B-f05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-327a62" alt="Licence MIT" /></a>
  </p>
</div>

Katchik est un outil natif léger pour capturer une fenêtre ou une zone, annoter l’image et enregistrer l’écran en vidéo. Les raccourcis ouvrent directement le cadrage. La capture annotable apparaît ensuite dans le même éditeur que les vidéos.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/accueil.png" alt="Accueil de Katchik avec les raccourcis de capture" />
      <sub>Un raccourci pour cadrer, annoter ou copier.</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/reglages-video.png" alt="Réglages de résolution, fréquence, microphone et son interne" />
      <sub>Des réglages vidéo séparés de l’accueil.</sub>
    </td>
  </tr>
</table>

## Capturer

Quand le pointeur survole une fenêtre ou une zone reconnue, Katchik en affiche le contour. Un clic bref la choisit. Un clic maintenu avec glisser dessine une zone libre. Sur le bureau, un clic choisit l’écran. **Échap** annule le cadrage.

| Action | Raccourci initial |
| --- | --- |
| Capturer et annoter | ⌃⇧A |
| Capturer et copier | ⌃⇧C |
| Filmer une zone | ⌃⇧R |

Modifiez les raccourcis dans **Raccourcis…**, depuis la barre des menus.

## Annoter

Écrivez du texte ou dessinez un rectangle, un ovale ou une flèche. Le texte accepte plusieurs polices et tailles, avec gras, italique, soulignement et barré. **Surligneur** trace un trait translucide à main levée. **Flou** s’applique à la zone d’image délimitée en glissant.

Cliquez avec **Étape** pour poser un numéro cerclé. Chaque image commence à 1. Les numéros se suivent automatiquement après la suppression d’une étape.

Sélectionnez une annotation pour la déplacer, la redimensionner ou la supprimer. Les poignées d’une flèche permettent d’ajuster ses deux extrémités.

**Copier** place l’image annotée dans le presse-papiers. **Enregistrer** crée un PNG dans Téléchargements.

## Enregistrer et découper des vidéos

Les réglages vidéo comprennent la fréquence d’images, la résolution, MOV ou MP4, H.264 ou HEVC, le micro et le son du Mac. Le choix du micro se fait avant chaque prise. Après l’enregistrement, Katchik ouvre la vidéo dans le lecteur intégré.

Dans **Découper**, gardez un extrait ou retirez un passage au milieu de la vidéo. Prévisualisez le résultat et enregistrez une nouvelle copie. L’original reste dans Téléchargements et dans l’historique.

## Retrouver ses captures

Les photos et les vidéos rejoignent l’historique local. Le bandeau au bas de l’éditeur donne accès aux douze captures récentes. La galerie complète permet de rouvrir une photo avec ses annotations ou de reprendre une vidéo.

Un double-clic sur l’icône de la barre des menus ouvre la galerie et met en évidence la dernière capture. **Historique des captures…** est la première commande du menu.

Dans **Tout voir**, le bouton **…** et le clic droit donnent accès aux actions de chaque vignette. **Afficher dans le Finder** sélectionne le PNG original archivé ou le fichier vidéo. **Épingler** place la capture dans la section **Épinglées**, en haut de la galerie. Les épingles sont conservées au redémarrage.

Pour supprimer une image, choisissez **Placer dans la corbeille**. Pour une vidéo, **Retirer de l’historique** enlève l’entrée de la galerie et conserve le fichier vidéo.

Dans **Historique › Réglages…**, choisissez le nombre maximal de captures à conserver ou **Illimité**. Par défaut, les photos et vidéos partagent 200 places, épingles comprises. Lors d’un nouvel ajout, Katchik retire les plus anciennes pour respecter cette limite. Si l’application d’un réglage entraîne un retrait immédiat, Katchik affiche le nombre de photos et de vidéos concernées avant de demander confirmation.

## Compatibilité

| macOS | Fonctionnalités |
| --- | --- |
| 14 ou ultérieur | Captures d’écran, annotations, historique |
| 15 ou ultérieur | Enregistrement vidéo |

Les captures utilisent l’accès système à l’enregistrement de l’écran. Le micro ne demande une autorisation que lorsqu’il est activé pour une prise vidéo.

## Compiler sur Mac

Il faut un Mac, Xcode avec Swift 5.9 ou ultérieur et les outils de ligne de commande Apple.

    git clone https://github.com/mberthelier94/katchik.git
    cd katchik
    ./build.sh

Le script compile et installe **Katchik.app** dans ~/Applications. Au premier build, il télécharge la version épinglée et vérifiée de l’outil de signature, puis crée une identité locale conservée hors du dépôt. Aucune identité ni clé privée n’est publiée avec le code.

Pour compiler sans installer l’application, lancez **swift build**. Pour les tests automatisés :

    swift test --scratch-path "$HOME/Library/Caches/fr.lumafr.declic/swiftpm"

## Confidentialité

Les captures, vidéos, annotations et aperçus de l’historique sont traités sur le Mac. Katchik ne demande pas de compte et n’envoie pas les captures vers un service en ligne.

## Licence

Katchik est distribué sous licence [MIT](LICENSE).
