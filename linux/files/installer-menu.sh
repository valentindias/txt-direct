#!/bin/sh
# Ajoute TXT-DIRECT au menu des applications (pour ton compte uniquement)
D=$(dirname "$(readlink -f "$0")")
mkdir -p "$HOME/.local/share/applications"
cat > "$HOME/.local/share/applications/txt-direct.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=TXT-DIRECT
Comment=Capture et extraction du télétexte des cassettes VHS
Exec="$D/txt-direct" %F
Icon=$D/icon.png
Categories=AudioVideo;Video;
Terminal=false
DESK
echo "TXT-DIRECT ajouté au menu des applications."
