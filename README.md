# TXT-DIRECT

Application de **capture du télétexte et de l'Antiope** (Mac, Windows, Linux ; ce document décrit surtout la version Mac) à partir d'une source vidéo analogique (magnétoscope VHS…),
avec le boîtier USB **August VGB100**. Elle enregistre les lignes VBI, décode le télétexte en direct sur la
puce graphique du Mac et l'affiche comme sur un téléviseur, avec un aperçu vidéo et son en temps réel.

- **Version actuelle** : 2.2.1 ([télécharger](https://github.com/valentindias/txt-direct/releases/latest))
- **Application** : `~/Applications/TXT-DIRECT.app` (≈ 165 Mo, autonome)
- **Sources** : `~/vm/vgb100/` (ce dossier)
- **Captures** : `~/Movies/Teletexte/` par défaut
- Mac mini Apple Silicon, macOS, aucune machine virtuelle ni pilote système

---

## Utilisation

1. Brancher le VGB100 **directement** sur un port USB du Mac (le hub d'un écran ou d'un dock peut faire perdre des données).
2. Ouvrir TXT-DIRECT, relier la sortie vidéo du magnétoscope à l'entrée choisie (onglet **Source**).
3. Lancer la lecture, cliquer **● ENREGISTRER** (⌘R) au-dessus des écrans. **■ ARRÊTER** : ⌘. (Cmd + point)
4. Le télétexte s'affiche à droite en direct ; à l'arrêt, l'archive (version corrigée, pages HTML) est produite.

### Fenêtre (4:3, 1200 × 900)

| Zone | Contenu |
|---|---|
| Ligne d'en-tête | `P100 TXT-DIRECT 100 … MER 16 DEC 01:30:00` : page demandée, page affichée, ● REC, date et heure |
| Au-dessus des écrans | Bouton ENREGISTRER / ARRÊTER, état (● REC + durée, initialisation…) |
| Écran gauche | **VIDÉO** : aperçu en direct 25 images/s + bouton 🔊 SON ; dessous, la bande du signal VBI |
| Écran droit | **TÉLÉTEXTE** : chaîne, date de diffusion, DIRECT, sous-page ; touches Fastext, ?RÉVÉLER, ACCENTS |
| Onglets | 1 SOURCE · 2 CAPTURE · 3 TÉLÉTEXTE · 4 JOURNAL · 5 PARAMÈTRES · 6 MDT |
| Barre du bas | ENTRÉE · DURÉE · IMAGES VBI · DÉBIT · TAILLE · ERR. USB · ERR. VIDÉO |

### Onglets

- **1 Source** : choix du boîtier (liste prévue pour en accueillir d'autres) et de l'entrée (Composite / S-Vidéo), état PRÊT / ABSENT / BLOQUÉ ; norme AUTO / PAL / SECAM ; couleur de l'image (saturation, équilibre bleu / rouge, teinte).
- **2 Capture** : nom, dossier, durée (jusqu'à l'arrêt ou fixe), décodage en direct, **arrêt automatique** sans télétexte depuis N minutes (fin de cassette), aperçu vidéo et son.
- **3 Télétexte** : fichier .vbi, Ouvrir / Extraire / Annuler, Finder / Web, **index des pages** (chiffre jaune = nombre de sous-pages). Si la cassette porte aussi de l'Antiope, boutons TELETEXTE et ANTIOPE au-dessus de l'écran ; l'onglet devient **ANTIOPE** quand elle est affichée : un bouton par service (programmes, météo, route), et ouverture d'un `…-antiope.json` sans le `.vbi`. Voir `ANTIOPE.md`.
- **4 Journal** : historique, traduit dans la langue choisie (même les messages déjà affichés).
- **5 Paramètres** : langue (FR / EN / PT / ES / DE / IT), fichiers produits, page de départ, accents par défaut, défilement des sous-pages, sorties NDI (« TXT-DIRECT Video » 720×576 25 i/s + son, « TXT-DIRECT Teletext » 1440×1080, fond transparent possible).
- **6 MDT** : envoi des captures à la Machine du Temps, après connexion avec un compte contributeur.

### Clavier (écran télétexte)

| Touche | Action |
|---|---|
| 3 chiffres | aller à une page |
| ↑ ↓ | page suivante / précédente |
| ← → | sous-page |
| R | révéler le texte masqué |

---

## Fichiers produits

Pour une capture `cassette-20261216-0130` :

| Fichier | Contenu | Réglable |
|---|---|---|
| `.vbi` | lignes VBI brutes, 51 840 o par image (36 lignes × 1440), ≈ 4,7 Go/h | « Supprimer le .vbi après extraction » (définitif, captures faites dans l'app uniquement) |
| `.t42` | paquets télétexte bruts (42 o) | conservé tant qu'aucune version corrigée n'existe |
| `-squash.t42` | version corrigée par recoupement des répétitions de pages | oui |
| `-html/` | pages au rendu téléviseur + sommaire `index.html` | oui (nécessite la version corrigée, fabriquée puis supprimée si besoin) |

**Rien d'autre n'est enregistré** : ni la vidéo, ni le son. L'aperçu passe par une mémoire partagée de ≈ 3 Mo,
supprimée à l'arrêt.

---

## Architecture

```
VGB100 (USB 2.0)
  │  bulk 0x85 : VBI        bulk 0x84 : vidéo UYVY        isochrone 0x83 : son PCM
  ▼
vgbcapture (C + libusb statique, dans le bundle)
  │  stdout → fichier .vbi          mmap $TMPDIR/txt-direct-apercu-<pid>.shm → image + son
  │  stderr → READY / STAT / ERR / WARN
  ▼
TXTDirect (SwiftUI)
  ├─ décodeur vhs-teletext (Python, ligne entière `-M viterbi` ; ancien mode OpenCL en secours) lisant le .vbi pendant qu'il grossit → pages en direct
  ├─ LiveVideoView (CALayer, 25 i/s) + LiveAudio (AVAudioEngine, ≈ 120 ms de latence)
  └─ à la fin : squash + HTML
```

### Sources

| Fichier | Rôle |
|---|---|
| `app/main.swift` | modèle : détection USB (IOKit), capture, décodage, réglages, journal, traductions |
| `app/ui.swift` | interface télétexte : thème, onglets, écrans, barres d'en-tête et du bas |
| `app/teletext.swift` | reconstitution et rendu des pages (police Bedstead, mosaïques, double hauteur, jeux nationaux) |
| `app/live.swift` | aperçu temps réel : lecture de la mémoire partagée, vidéo et son |
| `app/icon.swift` | génération de l'icône |
| `app/build.sh` | compile et installe `~/Applications/TXT-DIRECT.app` |
| `native/vgbcapture.c` | pilote USB en espace utilisateur (rejoue l'initialisation du pilote Linux cx231xx) |
| `native/*.seq` | séquences de commandes USB rejouées (voir ci-dessous) |
| `native/*.pcap` | traces USB enregistrées sous Linux (usbmon), source des séquences |
| `native/build_seqs.py`, `split_sessions.py`, `parse_pcap.py` | extraction des séquences à partir des traces |
| `tt-venv/` | environnement Python de vhs-teletext (patché : profil `-c cx231xx`), copié dans le bundle |
| `teletext-web/` | rendu HTML « téléviseur » (CSS, JS, police Bedstead, `install.sh`) |

### Compiler

```sh
cd ~/vm/vgb100/app && ./build.sh
```

Prérequis pour compiler : outils en ligne de commande Xcode (`swiftc`, `clang`), Homebrew `libusb` (lié statiquement),
le SDK NDI (`/Library/NDI SDK for Apple`, sa libndi arm64 est copiée dans `Contents/Frameworks`) et le Python autonome
`python-standalone/python` (python-build-standalone 3.13.18, copié allégé dans `Resources/decoder/python`).
L'app compilée n'a besoin de rien sur le Mac cible (Apple Silicon, macOS 14+). Copiée sur un autre Mac, elle est
signalée « endommagée » (signature ad hoc + quarantaine) : `xattr -dr com.apple.quarantine /Applications/TXT-DIRECT.app`. `@State` est inutilisable avec `swiftc` en ligne de commande
(pas de plugin de macros) : l'état d'interface vit dans `AppModel`.

---

## Le boîtier August VGB100 — ce qu'on a appris

- **USB** `1f4d:0102` (Geniatech), puce **Conexant CX23102**, pas de pilote macOS, pas UVC.
- Pris en charge sous Linux par `cx231xx` : on a **enregistré son trafic USB** (usbmon) et on le **rejoue** depuis le Mac avec libusb.

### Interfaces et points de terminaison

| Flux | Interface / alt | EP | Type | Format |
|---|---|---|---|---|
| Son | if 2 alt 1 | 0x83 | isochrone, paquets de 28 o (64 par transfert) | PCM S16LE 48 kHz stéréo (192 Ko/s) |
| Vidéo | if 3 **alt 0** | 0x84 | bulk (64 × 60 Ko) | lignes `ff 00 00 xx` + 1440 o UYVY ; `0x80` trame 1, `0xc0` trame 2 ; 290 lignes/trame ; ≈ 21 Mo/s |
| VBI | if 4 alt 0 | 0x85 | bulk (32 × 16 Ko) | lignes `ff 00 00 xx` + 1440 o ; `0x20` trame 1, `0x60` trame 2 (16 lignes chacune) ; `0xa0/0xe0` ignorées |

### Séquences

| Fichier | Contenu |
|---|---|
| `probe.seq` | branchement complet, dont le chargement du firmware (≈ 1 470 commandes) |
| `video.seq` | réglages vidéo — **avant** la sélection d'entrée, car ils réécrivent l'aiguillage en composite |
| `input0.seq` / `input1.seq` | entrée Composite / S-Vidéo |
| `start.seq` / `startv.seq` / `startav.seq` | démarrage : registre `0x18` = `10000004` (VBI), `18000004` (+ vidéo), `1c000004` (+ son) ; registre `0x04` = `00030000` ou `00930000` avec le son |

Format d'un enregistrement : 15 octets `<BBBHHHIH` (type 1 = contrôle / 2 = SET_INTERFACE, bmRequestType,
bRequest, wValue, wIndex, wLength, délai µs, longueur des données) suivis des données.

### Pièges rencontrés

- **Remise à zéro USB obligatoire** au début de chaque capture : sinon les réglages d'une capture précédente (S-Vidéo) dégradent le flux.
- **Le boîtier disparaît un instant** pendant cette remise à zéro : l'app ne doit pas y voir un débranchement.
- **Processus tué brutalement** → macOS garde le boîtier « occupé » (`UsbExclusiveOwner`) jusqu'à ce qu'on le débranche.
- **Blocages vidéo** (« stall ») avec de petits tampons : 64 × 60 Ko et un déblocage (`clear_halt`) fait hors des fonctions de rappel règlent le problème.
- `libusb_get_max_iso_packet_size` renvoie la taille de l'alt 0 (512) : il faut lire celle de l'alt 1 (28) dans le descripteur.
- Les 4 commandes de démarrage doivent partir **après** la soumission des transferts.
- **Windows : `libusb_reset_device` ne réinitialise pas le boîtier avec WinUSB** (il vide seulement les canaux). Un boîtier
  bloqué le restait d'une capture à l'autre. Le module coupe donc les flux avant et après chaque capture
  (registre `0x18`, bits `0x04` son, `0x08` vidéo, `0x10` VBI), puis fait un `clear_halt`.
- **Windows : RAW_IO nécessaire** sur les canaux vidéo et VBI (`libusb_endpoint_set_raw_io`, après le choix de l'alternative),
  sinon la vidéo finit par se bloquer. Seul, sur un boîtier déjà bloqué, il ne suffit pas.
- **Arrêt** : attendre le retour de tous les transferts avant de libérer leur mémoire (la 2.1.0 plantait sous Windows, code `0xC0000005`).

---

## Performances mesurées

| | Valeur |
|---|---|
| VBI | 25 images/s, 0 erreur USB, ≈ 15–16 paquets télétexte par image |
| Vidéo | 20,9 Mo/s, 0 erreur (25 images/s), VBI inchangé avec la vidéo |
| Son | 192 Ko/s |
| Processeur | ≈ 10 % app + 6 % module de capture pendant une capture avec aperçu |
| Décodage GPU | ≈ 24 images/s en qualité maximale (suit le direct) |

## Limites connues

- L'aperçu vidéo n'affiche que la trame 1 (720 × 288, étirée en 4:3) : fluide, un peu moins fin qu'un téléviseur.
- Les horloges du boîtier et du Mac dérivent : le son se recale d'un coup si l'écart dépasse 400 ms.
- La qualité du télétexte dépend de la cassette : les pages se corrigent mieux sur une capture longue (répétitions).
- Sortie NDI vidéo : trame 1 doublée ligne à ligne (720 × 576), pas de vrai entrelacé.
- Pas de signature Developer ID ni de notarisation : quarantaine à retirer sur chaque nouveau Mac.

---

## Historique

| Étape | |
|---|---|
| 1 | VM Linux (QEMU) + passage USB : vidéo correcte en EHCI, VBI instable |
| 2 | Pilote Linux patché pour débloquer le VBI, vhs-teletext + profil `cx231xx` |
| 3 | Application graphique (« Capture Télétexte ») : capture, décodage, rendu téléviseur |
| 4 | Décodage en direct sur la puce graphique du Mac, afficheur intégré, FR/EN/PT |
| 5 | **Pilote natif** (libusb) : plus de VM, 25 images/s, 0 erreur |
| 6 | Interface télétexte en 4:3, écrans en haut, onglets en bas, barres d'en-tête et du bas |
| 7 | Aperçu vidéo, puis **vidéo 25 i/s + son en temps réel** |
| 8 | Renommée **TXT-DIRECT**, paramètres, arrêt automatique, application autonome |
| 9 | VM et QEMU supprimés (≈ 4,4 Go libérés) |
| 2.0.x | Versions Windows et Linux, export HTML réécrit, filtre SECAM du télétexte, ES / DE |
| 2.1.0 | Onglet MDT, norme AUTO / PAL / SECAM, couleur de l'image, vote télétexte pondéré |
| 2.1.1 | Windows : erreurs vidéo sans fin et plantage à l'arrêt corrigés |
| 2.1.2 | Décodeur : lignes télétexte rejetées à tort quand la synchro commence au tout premier échantillon (marge `line_pad`) |
| 2.1.3 | Italien (6ᵉ langue) ; Windows et Linux : le bouton de capture redevient disponible après une capture ; onglet MDT : liste des captures corrigée |
| 2.2.0 | **Antiope** : détection, pages pendant l'enregistrement, extraction, envoi à MDT ; couleurs SECAM de l'aperçu corrigées ; norme et service affichés à gauche de l'heure |
| 2.2.1 | **Télétexte et Antiope lus en même temps** quand la bande porte les deux ; fausse bascule en Antiope corrigée ; onglet MDT : suit la capture ouverte, envoie les deux sur une seule fiche |

## Boîtiers pris en charge

| Boîtier | USB | Puce | État |
|---|---|---|---|
| August VGB100 (Geniatech OTG102) | 1f4d:0102 | Conexant CX23102 | testé (séquences relevées sur le matériel) |
| Hauppauge WinTV USB-Live 2 | 2040:c200 | Conexant CX23102 | dérivé du pilote Linux ; fonctionne sous Windows avec la 2.1.0 (retour d'un testeur), 2.1.1 non testée |

**EasyCap** : aucune n'est prise en charge. Sous ce nom se cachent plusieurs puces ; parmi les pilotes Linux consultés
(em28xx, stk1160, usbtv), seul em28xx (EM2860) donne le VBI brut, à 720 points par ligne. Il faudrait un autre module de capture.

`vgbcapture <seq> <entrée> <durée> <aperçu> <boîtier>` ouvre le boîtier demandé (ou le premier trouvé), repère
ses interfaces par leurs points d'accès (son 0x83, vidéo 0x84, VBI 0x85, HANC 0x86) et traduit les numéros
d'interface des séquences (relevées sur le VGB100 : 2/3/4/5). Séquences cherchées dans `vgb/<boîtier>/` puis `vgb/`.
Type de commande 3 = lecture-modification-écriture d'un octet I2C (données : masque, valeur).

Différences USB-Live 2 / OTG102 dans `cx231xx-cards.c` : S-Vidéo chrominance sur VIN_1_2 (au lieu de VIN_3_2 ;
le pilote n'écrit d'ailleurs pas ADC_INPUT_CH2 sur le VGB100) → `native/make_usblive2.py` ajoute
ADC_INPUT_CH2 (AFE 0x60, reg 0x48) bits [5:4] = 0 ; alt vidéo 3 + VANC 1 réglés avant l'initialisation
(contournement Linux des erreurs -71 sur EP0). Composite identique. `func_mode` ne sert qu'hors bande de base.

## Version Linux

`linux/` : même interface que Windows (Electron), archive `TXT-DIRECT-Linux-x64.tar.gz` construite depuis le Mac (`linux/build-linux.sh`). Droits USB via une règle udev (`sudo ./installer-udev.sh`). Détails : `linux/README.md`.

## Dépôt

| Dossier | Contenu |
|---|---|
| `app/` | App Mac (SwiftUI) : `build.sh` → `~/Applications/TXT-DIRECT.app` |
| `native/` | Module de capture `vgbcapture.c` (Mac + Windows), séquences `.seq`, traces USB et scripts qui les produisent |
| `windows/` | Version Windows (Electron) : `build-win.sh` → zip ; voir `windows/README.md` |
| `teletext-web/` | Rendu « téléviseur » des pages HTML (police Bedstead, CC0) |
| `vendor/teletext/` | vhs-teletext (Alistair Buxton, GPL-3.0, github.com/ali1234/vhs-teletext) **modifié** : profil `cx231xx`, marge de rééchantillonnage, `field_range` élargi |

Pour reprendre le travail sur un autre Mac : voir `REPRISE.md` (`./setup-decoder.sh` recrée `tt-venv/`).

Non suivis (reconstruits) : `tt-venv/` (Python 3.13 + numpy<2, scipy, pyopencl, click, tqdm, pyzmq, watchdog, puis
`vendor/teletext` copié dans son site-packages), `python-standalone/` (python-build-standalone 3.13 arm64),
`windows/deps/` (libusb Windows, Python 3.12 Windows, wheels), sorties de compilation, captures `.vbi`/`.t42`
et la trace vidéo `native/video-head.pcap` (280 Mo, trop lourde pour GitHub).
