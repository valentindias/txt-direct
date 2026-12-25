# TXT-DIRECT pour Windows

Portage Windows x64 de l'app Mac (`../app`), construit entièrement depuis le Mac :

```sh
cd ~/vm/vgb100/windows && ./build-win.sh      # → dist/TXT-DIRECT-Windows-x64.zip (≈ 220 Mo)
```

| Partie | Source | Windows |
|---|---|---|
| Module de capture | `../native/vgbcapture.c` (même fichier que Mac, `#ifdef _WIN32`) | mingw-w64 + libusb 1.0.30 statique (`deps/libusb-win`) → `vgbcapture.exe` |
| Décodeur | vhs-teletext (copie patchée de `../tt-venv`) | Python 3.12.16 autonome (`deps/python-win`) + modules `deps/wheels` (numpy 1.26.4, scipy 1.17.1, pyopencl, pyzmq…) ; lanceur `decoder/run_teletext.py` |
| Interface | `app/` Electron (`main.js`, `index.html`, `renderer.js`, `teletext.js` = portage de teletext.swift) | @electron/packager, win32 x64, asar |

- Python 3.12 et non 3.13 : numpy 1.26 n'existe pas pour 3.13 sous Windows et vhs-teletext utilise des fonctions retirées de numpy 2. Vérifié sur Mac avec un Python 3.12 identique : sorties deconvolve (-O et -C) et squash identiques octet par octet.
- Accès USB : pilote **WinUSB** sur le « Composite Parent » (Zadig), instructions dans l'app (onglet Source) et `LISEZMOI.txt` (FR/PT/EN).
- Différences du module sous Windows : arrêt par « q » sur l'entrée standard (ou tube fermé = app disparue), aperçu par fichier projeté (CreateFileMapping, même format TXD1), sortie standard en binaire. `vgbcapture --list` → lignes `DEV <boîtier> ok|nodriver|busy|error <vitesse>` (détection sans IOKit, sondée toutes les 2 s hors capture).
- Développement sur Mac : `cd app && npx electron .` utilise `../res-dev` (liens vers le module Mac `bin/vgbcapture-mac`, le Python Mac et tt-venv). Variables de test : `TXD_OPEN=fichier`, `TXD_EXTRACT=1`, `TXD_TAB=onglet`.
- WinUSB : flux coupés avant et après chaque capture (pas de vraie remise à zéro USB) et RAW_IO sur la vidéo et le VBI. `VGB_RAWIO=0` le désactive pour comparer ; le journal indique `RAW_IO … actif`. Après un blocage, le module coupe la vidéo, débloque le canal et repart (cas non rencontré en essai).
- Vérifié avec la 2.1.2 (VGB100, Windows 11) : décodage identique au Mac octet pour octet, avec et sans OpenCL ; sur un même extrait réel de 400 images, 10 545 lignes décodées contre 2 280 avec la 2.1.1.
- Vérifié avec la 2.1.1 (VGB100, Windows 11) : capture de 11 min 30, 17 058 images VBI, 0 erreur vidéo ; captures enchaînées Composite / S-Vidéo sans blocage (module seul). Avec la 2.1.0 : 122 584 erreurs vidéo en 12 min 30.
- Pas encore : NDI, arrêt automatique, sous-pages auto, aperçu S-Vidéo vérifié. Non signé (SmartScreen : « Exécuter quand même »).
