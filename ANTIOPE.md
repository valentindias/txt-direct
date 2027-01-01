# Antiope — point de reprise (31 décembre 2026)

Réuni à `main` pour la 2.2.0. Décodeur en ligne de commande, **essayé sur de vraies cassettes**, et intégré aux apps **Mac**
et **Windows**. Linux : même interface, extraction essayée dans une machine virtuelle (mêmes 97 pages que sur Mac), jamais avec un boîtier.

| Cassette (VGB100) | Durée | Paquets | Pages proposées | Sans octet manquant | 20 octets manquants au plus |
|---|---|---|---|---|---|
| TF1, 12 juillet 1984, V2000 | 10 min | 33 553 | 351 | 119 | 184 |
| TF1, janvier 1987, VHS, environ 80 % de paquets perdus | 8 min | 23 295 | 191 | 36 | 89 |
| TF1, 20 juillet 1984 (`cassette-20261230-2257`), avant le tri | 15 min | 97 685 | 629 | 298 | |
| France 3, « FR3.NAT1 » | 17 s | 388 | 1 | | |

Voies de TF1 : 001 programmes, 004 Antiope Route, 007 Antiope Météo. Ces nombres datent d'avant le tri : ils comptent
des doublons et quelques mélanges de pages. « Sans octet manquant » ne veut pas dire sans faute : il reste des lettres fausses, surtout sur la route.

## Langues : fait
L'italien est fusionné dans `main`, puis `main` dans cette branche (30 décembre).
- `tr(...)` et `say(...)` (Windows, Linux) prennent **6 textes** : fr, en, pt, es, de, it. Tout nouveau texte doit les avoir tous.
- Corrigé dans `main` : le journal Windows/Linux n'avait pas l'italien et affichait « undefined » à chaque ligne.
- **2.2.0 publiée le 31 décembre** avec l'Antiope et l'affichage de la norme.

## À faire, dans l'ordre
1. **Norme reçue à gauche de l'heure : fait** (Mac, Windows, Linux) pour le télétexte, `TELETEXTE · CEEFAX`.
   - Norme seule si le service n'est pas reconnu ; rien tant qu'aucune page n'est reçue. Essai : `tests/service.sh`.
   - Services : liste `ttServices` (`app/teletext.swift`), à garder identique à `SERVICES` (`windows/app/teletext.js`).
     Noms cherchés dans l'en-tête des pages et le paquet 8/30, 2 lectures au moins. Reconnus sur de vraies captures :
     ZDFtext et RTP Texto ; les autres noms seulement sur des paquets fabriqués. RTBF et « tt-TV1 » ne sont pas dans la liste.
     Teletext Ltd n'est pas reconnu (nom trop général).
   - Reste « ANTIOPE », qui suppose le point 3. Normes C (NABTS) et D (JTES) laissées de côté.
2. **Vraies captures : fait** (tableau ci-dessus). Doublons et morceaux de pages triés à l'extraction (pas encore
   pendant l'enregistrement). Reste à réduire les lettres fausses. L'assemblage a été accéléré (31 décembre) :
   environ 3 min 20 pour la cassette de 1984, avec 6 processus sur un Mac chargé, pour presque les mêmes pages.
3. **App Mac : fait** (détection, extraction après l'enregistrement, affichage, export). Essayé avec un faux boîtier qui
   rejoue la cassette de 1984 ; puis captures réelles faites par Valentin. Pages affichées pendant
   l'enregistrement (`vendor/teletext/didon_live.py`). **App Windows : fait**, extraction essayée
   avec le vrai boîtier (TF1, 20 juillet 1984). Linux : reste un essai avec un vrai boîtier.
4. Émission d'Antiope dans TXT-INJECT ; `tests/antiope_signal.py` peut servir de base.

## Utiliser
```sh
PYTHONPATH=vendor tt-venv/bin/python3 -m teletext.antiope capture.vbi dossier/   # .didon, .npz, .txt, index.html
PYTHONPATH=vendor tt-venv/bin/python3 -m teletext.antiope dossier/capture.didon pages/  # sans relire le signal
tests/antiope.sh                                                                 # essais, environ 30 s
```

## Fichiers
| Fichier | Rôle |
|---|---|
| `vendor/teletext/antiope.py` | signal → paquets Didon → articles → écran (texte et HTML) |
| `vendor/teletext/didon_assembly.py` | reconstitue une page à partir de plusieurs réceptions incomplètes |
| `tests/antiope.py`, `antiope_signal.py` | générateur de signal, règles du langage, dégradations, non-confusion avec le télétexte |

## Dans les apps (Mac : `app/antiope.swift`, `AppModel` ; Windows et Linux : `windows/app/renderer.js`, `antiope.js`)
- **Détection** : `--probe last` sur les 100 dernières images, 12 s après le début puis toutes les 11 s environ ; `--probe all` sur des
  extraits répartis dans le fichier pour « Extraire ». Critère : une voie avec au moins 8 paquets pleins (32 octets). Le
  télétexte ordinaire et les simples identifications de réseau (France 3 : voies 410 et 063) n'y arrivent pas.
- **Les deux à la fois** (depuis la 2.2.1) : une bande peut porter l'Antiope et le télétexte sur des lignes différentes
  (France 2, 20 février 1994). Le décodeur de télétexte continue, `--live` lit l'Antiope à côté et montre des pages provisoires ;
  à la fin, l'extraction du télétexte passe d'abord, puis celle de l'Antiope reprend ses paquets (`--resume`).
  Le `.vbi` n'est alors jamais supprimé, même si le réglage le demande.
  Onglet 6 : une bande qui porte les deux part sur **une seule fiche** MDT (norme `teletext+antiope`, il faut MDT 0.14.0 en ligne) ; le menu « À envoyer » permet de n'en choisir qu'un. Antiope de moins de 3 pages (mire) : télétexte seul par défaut.
- **Écran choisi d'office** : le télétexte s'il est vrai (`TeletextStore.real` : 3 lignes de lettres et d'espaces ; l'Antiope lue comme
  du télétexte n'en donne aucune), sinon l'Antiope si elle a de vraies pages (`antiopeReal` : 3 numéros différents avec du texte sur
  une voie ; une mire « TEST 2 » en page 010 ne compte pas). Boutons TELETEXTE et ANTIOPE au-dessus de l'écran.
  Sans vrai télétexte, le `.t42` de charabia est supprimé après l'extraction.
- **Résultat** : dossier `<capture>-antiope/`, avec `index.html`, un `.txt` par page, `.didon`, `.npz` et `<capture>-antiope.json` (lu par l'app, à envoyer à MDT par l'onglet 6 ou par l'import du site ; s'ouvre aussi seul, sans le `.vbi`, dans l'onglet 3).
- Bouton « TELETEXTE » : extraction ordinaire quand même, pour une cassette qui porte les deux.

## Dans l'app Windows (`windows/app/antiope.js`, `renderer.js`, `windows/decoder/run_antiope.py`)
- Même fonctionnement que sur Mac. Windows n'a pas de SIGTERM : `--live --stdin` s'arrête quand l'entrée standard se ferme.
  Ne jamais lire cette entrée dans un fil bloquant : les processus fils ne démarrent plus (`input_closed()` la sonde).

## Couleur SECAM de l'aperçu (`native/vgbcapture.c`)
- En passant en SECAM, la puce se cale une fois sur deux dans un mauvais état (voile violet), avec les mêmes registres.
  La colonne de gauche, noire, le trahit : `veil_check()` la surveille et `std_reroll()` repasse par PAL (au moins 0,1 s), 16 fois au plus.
  Essayé avec une seule cassette et un seul magnétoscope.

## Magazines (listes TDF de 1981-1982 et de mars 1985)
- TF1 : 1 Vision Plus puis Antiope 1, 4 Route, 7 Météo (Antenne 2 en 1981). Antenne 2 : 2 (1982), 123 (1985). FR3 : 5 (1981).
  Canal+ : 0, 22, 75. Sous-titres : magazine 96, page 10. 061, 063 et B01 n'y figurent pas.

## Le format en bref
- 6,203125 Mbit/s, 320 bits par ligne : `55 55 E7`, préfixe de 5 octets en Hamming 8/4 (voie sur 3, indice de
  continuité, format), puis 32 octets de données. Tous les octets ont une parité impaire, Hamming compris : le Viterbi s'en sert.
- Page = « article » `SOH RS`, en-tête Hamming, codes vidéotex, `ETX EOT`.
- Fichier `.didon` : 37 octets par paquet, dans l'ordre de réception. Le `.npz` voisin garde l'instant et le résidu de chaque paquet : sans lui,
  pas d'assemblage.

## Cassettes abîmées
- **Vitesse** : chaque ligne est lue un peu plus vite ou plus lentement (souvent +0,15 à +0,6 %). Plusieurs horloges sont
  essayées, puis suivies le long de la ligne. Sans cela, le décodeur glisse d'un bit (`E` lu `K`).
- **Assemblage** : pour les voies qui perdent plus de 15 % des paquets. L'indice de continuité et l'heure donnent la place de
  chaque paquet, les réceptions d'une même page sont alignées, puis chaque octet est voté.
  Presque tout le temps part dans la recherche des réceptions : FFT pour les octets fréquents, comptage pour les autres.
  Les longues bandes sont découpées en sections d'environ 8 min qui se chevauchent.
- **Tri** (`distinct`) : chaque paquet appartient à une seule page. Un article qui n'explique pas mieux que les autres au moins 10 %
  de ses paquets est retiré. V2000 de 1984 : 342 → 177 versions. Une mise à jour de quelques caractères est perdue.
- **Numéros** (`repair_header`) : l'en-tête est un code de Hamming, un bit faux par octet est corrigé même sans la parité.
- Essai « abîmée » : 3 paquets sur 4 perdus, 12 pages exactes sur 12 avec 32 passages (8 sur 12 avec 24).

## Pièges
- `multiprocessing.Pool` : toujours `close()` puis `join()`. Sortir du `with` tue les processus, et bloque pour toujours si l'un
  d'eux vient de démarrer (vu sur une voie à 4 pages).
- Ne pas décoder pendant une capture sur la même machine : des images VBI sont perdues.
- Sur du télétexte ordinaire, quelques lignes passent encore pour des paquets Didon (18 pour 1 000 images au pire), sans donner de page.
- N'apprendre la réponse du signal que sur les lignes qui ressemblent nettement à la synchro (`SURE`) : sinon du
  télétexte ordinaire finit par passer pour de l'Antiope. Un seuil sur le résidu seul empêche de lire un signal très propre.
- Les messages en plusieurs étapes (octet Y14) ne sont pas assemblés. État latent ignoré, fond transparent montré en noir.
- Le générateur et le décodeur viennent de la même lecture de la norme : une erreur commune ne serait pas vue.

## Références
- TDF, *Didon-Antiope, spécifications techniques*, document 1.82, septembre 1981 :
  <https://archives.doctsf.com/documents/feuilleter_document.php?num_doc=129627>. Pages 18-19 (mouvements du curseur) absentes du scan.
- UIT-R BT.653-3, système A.
- Autres décodeurs : `AssunaYuuki/teletext_rescue` (GPL-3) ; `itewreed/antiope-decoder` (sans licence : ne pas reprendre son code).
