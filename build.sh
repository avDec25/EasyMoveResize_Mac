#!/bin/sh
# Builds EasyMoveResize.app (menu-bar only). Run: ./build.sh && cp -R EasyMoveResize.app /Applications/
set -e
cd "$(dirname "$0")"
A=EasyMoveResize.app
rm -rf $A; mkdir -p $A/Contents/MacOS $A/Contents/Resources
swiftc -O main.swift -o $A/Contents/MacOS/EasyMoveResize
cat > $A/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>EasyMoveResize</string>
<key>CFBundleIdentifier</key><string>local.easymoveresize</string>
<key>CFBundleName</key><string>EasyMoveResize</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
I=$(mktemp -d)/i.iconset; mkdir $I
for n in 16 32 128 256 512; do
  sips -z $n $n move-button.png --out $I/icon_${n}x${n}.png >/dev/null
  sips -z $((n*2)) $((n*2)) move-button.png --out $I/icon_${n}x${n}@2x.png >/dev/null
done
iconutil -c icns $I -o $A/Contents/Resources/AppIcon.icns
cp move-button.png $A/Contents/Resources/
# Stable self-signed identity (created once) so macOS keeps the Accessibility grant across rebuilds.
ID="EasyMoveResize Dev"
if ! security find-identity -p codesigning | grep -q "$ID"; then
  T=$(mktemp -d)
  printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=%s\n[ext]\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' "$ID" > $T/c.cnf
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config $T/c.cnf -keyout $T/k.pem -out $T/c.pem 2>/dev/null
  openssl pkcs12 -export -legacy -inkey $T/k.pem -in $T/c.pem -name "$ID" -passout pass:x -out $T/c.p12 2>/dev/null \
    || openssl pkcs12 -export -inkey $T/k.pem -in $T/c.pem -name "$ID" -passout pass:x -out $T/c.p12
  if security import $T/c.p12 -P x -T /usr/bin/codesign >/dev/null && security add-trusted-cert -p codeSign $T/c.pem; then :
  else ID=-; echo "note: cert setup failed, using ad-hoc signing (permission will reset each build)"; fi
fi
codesign --force --sign "$ID" $A
