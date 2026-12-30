# TXT-DIRECT pour Linux

Même interface que la version Windows (`../windows/app`, Electron), empaquetée pour Linux x64.

## Construire (depuis le Mac)

```
./build-linux.sh        # → dist/TXT-DIRECT-Linux-x64.tar.gz
```

Prérequis (dans `deps/`, hors dépôt) :
- `zig` (Homebrew) pour compiler `../native/vgbcapture.c` (cible glibc 2.28) ;
- `deps/libusb-linux` : libusb 1.0.30 statique, configurée `--disable-udev`
  (`CC="zig cc -target x86_64-linux-gnu.2.28" ./configure --host=x86_64-linux-gnu --disable-udev --disable-shared`) ;
- `deps/python-linux` : python-build-standalone 3.12.16 x86_64-unknown-linux-gnu (install_only_stripped) ;
- `deps/wheels` : numpy 1.26.4, scipy 1.17.1, pyopencl, pyzmq, watchdog… en manylinux cp312
  (`pip download --platform manylinux_2_28_x86_64 --python-version 3.12 --only-binary=:all:`).

## Contenu de l'archive

- `txt-direct` : lanceur (Electron avec `--no-sandbox` : le bac à sable Chromium exige un binaire SUID root) ;
- `txt-direct-bin` : l'exécutable Electron (pas `TXT-DIRECT`, qui se confondrait avec le lanceur sur un disque Mac insensible à la casse) ;
- `installer-udev.sh` + `60-txt-direct.rules` : droits USB pour l'utilisateur (une fois, avec sudo) ;
- `installer-menu.sh` : entrée dans le menu des applications ;
- `resources/res` : module de capture, séquences, décodeur Python, styles HTML.

## Particularités Linux

- Le pilote noyau `cx231xx` prend le boîtier au branchement : le module le détache pendant la capture
  (`libusb_set_auto_detach_kernel_driver`) et il revient ensuite. `--list` ne le dérange pas.
- Sans règle udev, le boîtier est signalé `noperm` (onglet Source : instructions).
- Le décodeur force le mode multiprocessing `spawn` (comme Mac et Windows).

## Vérifié (VM Ubuntu 24.04 ARM sous Lima, binaires x64 via Rosetta)

- module de capture : démarre, `--list` et `ERR nodevice` corrects (pas de boîtier USB dans la VM) ;
- décodeur : décodage, correction et HTML identiques octet pour octet au Mac ;
- interface : s'ouvre et s'affiche correctement (Xvfb).
- Sous Rosetta, le décodage à plusieurs processus se bloque ; le même code en ARM natif fonctionne
  (fork comme spawn). À confirmer sur un vrai PC x64.
- 2.1.1, 2.1.2 et 2.1.3 : seulement construites (aucune exécution sous Linux).
- 2.2.0 : dans la VM, interface démarrée et extraction Antiope avec les mêmes 97 pages que sur Mac. Aucun essai avec un vrai boîtier.
