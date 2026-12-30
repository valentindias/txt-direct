# Antiope — point de reprise (30 décembre 2026)

Branche `antiope`. Décodeur en ligne de commande, **essayé seulement sur un signal de synthèse** : jamais sur une vraie
cassette, pas encore dans l'app.

Mise à jour du 30/12/2026 : premier vrai signal Didon lu, sur une cassette France 3 (VGB100, 17 s) : 332 paquets, canaux
410 et 063, une page très courte « FR3.NAT1 ». Toujours aucune vraie page Antiope (mise en page, couleurs).

## Langues : fait
L'italien est fusionné dans `main`, puis `main` dans cette branche (30 décembre).
- `tr(...)` et `say(...)` (Windows, Linux) prennent **6 textes** : fr, en, pt, es, de, it. Tout nouveau texte doit les avoir tous.
- Corrigé dans `main` : le journal Windows/Linux n'avait pas l'italien et affichait « undefined » à chaque ligne.
- **2.1.3 publiée le 30 décembre** depuis `main`, sans l'affichage de la norme ni l'Antiope (prévus pour la version suivante).

## À faire, dans l'ordre
1. **Norme reçue à gauche de l'heure : fait** (Mac, Windows, Linux) pour le télétexte, `TELETEXTE · CEEFAX`.
   - Norme seule si le service n'est pas reconnu ; rien tant qu'aucune page n'est reçue. Essai : `tests/service.sh`.
   - Services : liste `ttServices` (`app/teletext.swift`), à garder identique à `SERVICES` (`windows/app/teletext.js`).
     Noms cherchés dans l'en-tête des pages et le paquet 8/30, 2 lectures au moins. Reconnus sur de vraies captures :
     ZDFtext et RTP Texto ; les autres noms seulement sur des paquets fabriqués. RTBF et « tt-TV1 » ne sont pas dans la liste.
     Teletext Ltd n'est pas reconnu (nom trop général).
   - Reste « ANTIOPE », qui suppose le point 3. Normes C (NABTS) et D (JTES) laissées de côté.
2. Essayer le décodeur sur une vraie capture `.vbi` d'Antiope (chaîne française des années 80). Les anciennes captures
   du VGB100 conviennent : la ligne Antiope (10,5 à 62,1 µs) tient dans la fenêtre enregistrée.
3. Intégrer à l'app : détection automatique de la norme, affichage en direct, export.
4. Émission d'Antiope dans TXT-INJECT ; `tests/antiope_signal.py` peut servir de base.

## Utiliser
```sh
PYTHONPATH=vendor tt-venv/bin/python3 -m teletext.antiope capture.vbi dossier/   # .didon, .txt, index.html
tests/antiope.sh                                                                 # essais, environ 30 s
```

## Fichiers
| Fichier | Rôle |
|---|---|
| `vendor/teletext/antiope.py` | signal → paquets Didon → articles → écran (texte et HTML) |
| `tests/antiope.py`, `antiope_signal.py` | générateur de signal, règles du langage, dégradations, non-confusion avec le télétexte |

## Le format en bref
- 6,203125 Mbit/s, 320 bits par ligne : `55 55 E7`, préfixe de 5 octets en Hamming 8/4 (voie sur 3, indice de
  continuité, format), puis 32 octets de données. Tous les octets ont une parité impaire, Hamming compris : le Viterbi s'en sert.
- Page = « article » `SOH RS`, en-tête Hamming, codes vidéotex, `ETX EOT`.
- Fichier `.didon` : 37 octets par paquet, dans l'ordre de réception.

## Pièges
- N'apprendre la réponse du signal que sur les lignes qui ressemblent nettement à la synchro (`SURE`) : sinon du
  télétexte ordinaire finit par passer pour de l'Antiope. Un seuil sur le résidu seul empêche de lire un signal très propre.
- Les messages en plusieurs étapes (octet Y14) ne sont pas assemblés. État latent ignoré, fond transparent montré en noir.
- Le générateur et le décodeur viennent de la même lecture de la norme : une erreur commune ne serait pas vue.

## Références
- TDF, *Didon-Antiope, spécifications techniques*, document 1.82, septembre 1981 :
  <https://archives.doctsf.com/documents/feuilleter_document.php?num_doc=129627>. Pages 18-19 (mouvements du curseur) absentes du scan.
- UIT-R BT.653-3, système A.
- Autres décodeurs : `AssunaYuuki/teletext_rescue` (GPL-3) ; `itewreed/antiope-decoder` (sans licence : ne pas reprendre son code).
