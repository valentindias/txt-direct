# Antiope — point de reprise (29 décembre 2026)

Branche `antiope`. Décodeur en ligne de commande, **essayé seulement sur un signal de synthèse** : jamais sur une vraie
cassette, pas encore dans l'app.

## AVANT TOUT : intégrer les langues, ensuite seulement l'Antiope
L'italien (6e langue) est dans la branche `italien`, à intégrer à `main` **avant** cette branche. Il modifie presque tous
les textes de `app/`, `windows/app/` et `mdt-panel/` : commencer l'affichage de la norme sans lui créerait des conflits.
```sh
git fetch && git switch main && git pull
git merge origin/italien            # 1. les langues ; vérifier l'app, puis git push
git switch antiope && git pull
git merge main                      # 2. l'Antiope repart de main avec l'italien
```
- `tr(...)` prend maintenant **6 textes** : fr, en, pt, es, de, it. Tout nouveau texte doit les avoir tous.
- `txt-inject` : déjà fait, l'italien est dans `main` et la 1.1 est publiée. Rien à y fusionner.
- TXT-DIRECT se compile sur le Mac Mini. Proposition : sortir la **2.1.3** juste après l'étape 1, sans attendre l'Antiope.
  Elle apporterait l'italien, le correctif du bouton « Grabar » et celui de la liste des captures de l'onglet MDT.
  Fermer ensuite le ticket n° 1.
- Demander l'accord de Valentin avant de publier une version.

## À faire, dans l'ordre
1. **Barre du haut de TXT-DIRECT, à gauche de l'heure : afficher la norme reçue, puis le service s'il est reconnu**
   (présentation validée par Valentin) :
   `TÉLÉTEXTE · CEEFAX   MAR 29 DEC 09:15:00` / `ANTIOPE   MAR 29 DEC 09:15:00`
   - Norme seule si le service n'est pas reconnu. « ANTIOPE » suppose le point 3.
   - Ceefax, Oracle, Teletext Ltd, 4-Tel, Videotext, Teletekst sont des services de la norme B (WST), pas des normes.
     Nom à chercher dans l'en-tête des pages (rangée 0) ou le paquet 8/30.
   - Normes C (NABTS) et D (JTES) laissées de côté : surtout du 525 lignes, que l'app ne capture pas.
   - Mac (`app/ui.swift`, `app/main.swift`), puis Windows et Linux (`windows/app/`), dans les 6 langues.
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
