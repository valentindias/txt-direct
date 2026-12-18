#!/bin/sh
# Installe la règle USB de TXT-DIRECT (à lancer une seule fois : sudo ./installer-udev.sh)
set -e
if [ "$(id -u)" != 0 ]; then echo "Lance-le avec sudo : sudo $0"; exit 1; fi
D=$(dirname "$(readlink -f "$0")")
install -m 644 "$D/60-txt-direct.rules" /etc/udev/rules.d/60-txt-direct.rules
udevadm control --reload-rules
udevadm trigger --subsystem-match=usb --attr-match=idVendor=1f4d || true
udevadm trigger --subsystem-match=usb --attr-match=idVendor=2040 || true
echo "Règle installée. Débranche puis rebranche le boîtier."
