#!/bin/zsh
# Construit TXT-DIRECT pour Linux x64 depuis le Mac → dist/TXT-DIRECT-Linux-x64.tar.gz
#   module de capture : ../native/vgbcapture.c compilé avec zig cc (glibc 2.28) + libusb statique sans udev
#   décodeur          : Python 3.12 autonome (deps/python-linux) + modules manylinux (deps/wheels) + vhs-teletext
#   interface         : ../windows/app (Electron, la même que sous Windows)
set -e
L="${0:A:h}"; V="$L/.."; W="$V/windows"
cd "$L"
B="$L/build"; R="$B/res"
rm -rf "$B" && mkdir -p "$R/bin" "$R/vgb/usblive2" "$R/decoder/site-packages"

# 1. Module de capture
zig cc -target x86_64-linux-gnu.2.28 -O2 -Wall -s -I deps/libusb-linux/include/libusb-1.0 \
  -o "$R/bin/vgbcapture" "$V/native/vgbcapture.c" deps/libusb-linux/lib/libusb-1.0.a -lpthread
python3 "$V/native/make_usblive2.py" >/dev/null
cp "$V"/native/{probe,input0,input1,start,video,startv,startav}.seq "$R/vgb/"
cp "$V"/native/usblive2/*.seq "$R/vgb/usblive2/"

# 2. Décodeur : Python allégé
rsync -a --exclude '/include' --exclude '/share' --exclude '/lib/tcl*' --exclude '/lib/tk*' --exclude '/lib/itcl*' \
  --exclude '/lib/thread*' --exclude '/lib/libtcl*' --exclude '/lib/libtk*' --exclude '/lib/pkgconfig' \
  --exclude '/lib/python3.12/test' --exclude '/lib/python3.12/idlelib' --exclude '/lib/python3.12/tkinter' \
  --exclude '/lib/python3.12/turtledemo' --exclude '/lib/python3.12/ensurepip' --exclude '/lib/python3.12/config-3.12-*' \
  --exclude '/lib/python3.12/site-packages/pip*' --exclude '_tkinter*' --exclude '/bin/pip*' --exclude '/bin/idle*' \
  --exclude '/bin/pydoc*' --exclude '/bin/2to3*' --exclude '__pycache__' \
  deps/python-linux/python/ "$R/decoder/python/"
for w in deps/wheels/*.whl; do unzip -q -o "$w" -d "$R/decoder/site-packages"; done
rsync -a --exclude '__pycache__' "$V/tt-venv/lib/python3.13/site-packages/teletext" "$R/decoder/site-packages/"
cp "$V"/vendor/teletext/{antiope,didon_assembly,didon_live}.py "$R/decoder/site-packages/teletext/"   # Antiope
find "$R/decoder/site-packages" -type d \( -name tests -o -name __pycache__ \) -prune -exec rm -rf {} +
cp "$W"/decoder/run_{teletext,antiope}.py "$R/decoder/"
mkdir -p "$R/teletext-web"
cp "$V"/teletext-web/{teletext-base.css,teletext.css,teletext-noscanlines.css,cssswitch.js,bedstead.otf} "$R/teletext-web/"

# 3. Icône et police (les mêmes que pour Windows)
[ -f "$W/app/icon.png" ] || sips -z 256 256 "$W/icon-1024.png" --out "$W/app/icon.png" >/dev/null
cp "$V/teletext-web/bedstead.otf" "$W/app/"
rm -rf "$W/app/mdt-panel" && cp -R "$V/mdt-panel" "$W/app/mdt-panel" && cp "$V/teletext-web/bedstead.otf" "$W/app/mdt-panel/"   # onglet MDT

# 4. Application Electron pour Linux
cd "$W/app"
npx --yes @electron/packager@20 . TXT-DIRECT --platform=linux --arch=x64 --executable-name=txt-direct-bin --out="$B/pkg" --overwrite \
  --extra-resource="$R" --asar --app-copyright="TXT-DIRECT" \
  --ignore='^/node_modules' --ignore='\.sh$' --ignore='\.ico$' >/dev/null
cd "$L"
P="$B/pkg/TXT-DIRECT-linux-x64"
cp files/{txt-direct,installer-udev.sh,installer-menu.sh,60-txt-direct.rules} LISEZMOI.txt "$P/"
cp "$W/app/icon.png" "$P/icon.png"
# liens de Python : le packager les rend absolus (chemins du Mac) → relatifs
for l in "$P"/resources/res/decoder/python/bin/*(@); do t=$(readlink "$l"); ln -sf "${t:t}" "$l"; done
chmod +x "$P"/{txt-direct-bin,txt-direct,installer-udev.sh,installer-menu.sh} "$P/resources/res/bin/vgbcapture"
mkdir -p dist && rm -f dist/TXT-DIRECT-Linux-x64.tar.gz
(cd "$B/pkg" && mv TXT-DIRECT-linux-x64 TXT-DIRECT && COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname root -czf "$L/dist/TXT-DIRECT-Linux-x64.tar.gz" TXT-DIRECT)
ls -la dist/TXT-DIRECT-Linux-x64.tar.gz
