#!/usr/bin/env bash
# Gera dist/s20g-rgb_<versão>_amd64.deb e dist/s20g-rgb-<versão>-linux-x64.tar.gz.
# Uso: packaging/package.sh   (não precisa de root)
set -euo pipefail
umask 022 # pastas do pacote em 755, sem escrita para o grupo
cd "$(dirname "$0")/.."

ID=io.github.lksayajjym.s20g_rgb
PKG=s20g-rgb
VERSION=$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' pubspec.yaml)
ARCH=amd64
BUNDLE=build/linux/x64/release/bundle
DIST=dist

./build.sh release
rm -rf "$DIST"
mkdir -p "$DIST"

# ---------------------------------------------------------------- .deb
ROOT="$DIST/deb/${PKG}_${VERSION}_${ARCH}"
mkdir -p "$ROOT/DEBIAN" "$ROOT/opt/$PKG" "$ROOT/usr/bin" "$ROOT/usr/share/doc/$PKG"
cp -a "$BUNDLE/." "$ROOT/opt/$PKG/"
chmod -R u=rwX,go=rX "$ROOT/opt/$PKG"
install -Dm644 "packaging/$ID.desktop" "$ROOT/usr/share/applications/$ID.desktop"
install -Dm644 "packaging/$ID.svg" "$ROOT/usr/share/icons/hicolor/scalable/apps/$ID.svg"
install -Dm644 "packaging/$ID.policy" "$ROOT/usr/share/polkit-1/actions/$ID.policy"
ln -s "/opt/$PKG/s20g_rgb" "$ROOT/usr/bin/$PKG"
install -m644 README.md "$ROOT/usr/share/doc/$PKG/README.md"
install -m644 LICENSE "$ROOT/usr/share/doc/$PKG/copyright"

SIZE=$(du -sk --exclude=DEBIAN "$ROOT" | cut -f1)
cat > "$ROOT/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION
Architecture: $ARCH
Maintainer: LkSayajjym <https://github.com/LkSayajjym>
Installed-Size: $SIZE
Depends: libgtk-3-0t64 | libgtk-3-0, pkexec | policykit-1
Section: utils
Priority: optional
Homepage: https://github.com/LkSayajjym/s20g-rgb
Description: Controle do RGB do SSD XPG Spectrix S20G
 App desktop para controlar os LEDs do SSD XPG Spectrix S20G no Linux:
 cores por LED, 13 efeitos de hardware, velocidade, direção e restauração
 da cor ao iniciar o sistema. Projeto não oficial, sem relação com a XPG.
EOF

cat > "$ROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
# Migra serviços antigos (v1.0.0 em /usr/local/lib, ou cópia em /var/lib) para o helper em /opt.
UNIT=/etc/systemd/system/s20g-rgb.service
if [ -f "$UNIT" ] && grep -qE '/usr/local/lib/s20g-rgb|/var/lib/s20g-rgb' "$UNIT"; then
  # Troca o primeiro ExecStart e apaga os demais (a unit do app só tem um).
  sed -i -e '0,/^ExecStart=/s|^ExecStart=.*|ExecStart=/opt/s20g-rgb/s20g_helper --boot|' \
         -e '/^ExecStart=/{/^ExecStart=\/opt\/s20g-rgb\/s20g_helper --boot$/!d}' "$UNIT"
  grep -q '^TimeoutStartSec=' "$UNIT" || sed -i '0,/^ExecStart=/{/^ExecStart=/a TimeoutStartSec=30
}' "$UNIT"
  systemctl daemon-reload >/dev/null 2>&1 || true
  rm -rf /usr/local/lib/s20g-rgb /var/lib/s20g-rgb
fi
exit 0
EOF

# Ao remover, apaga também o serviço de inicialização criado pelo app.
cat > "$ROOT/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = remove ]; then
  if [ -f /etc/systemd/system/s20g-rgb.service ]; then
    systemctl disable s20g-rgb.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/s20g-rgb.service
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  rm -rf /usr/local/lib/s20g-rgb /var/lib/s20g-rgb
fi
exit 0
EOF

cat > "$ROOT/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
# O estado salvo é configuração: só some no purge.
if [ "$1" = purge ]; then rm -f /etc/s20g-rgb.json; fi
update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
exit 0
EOF
chmod 755 "$ROOT/DEBIAN/postinst" "$ROOT/DEBIAN/prerm" "$ROOT/DEBIAN/postrm"

dpkg-deb --root-owner-group --build "$ROOT" "$DIST/${PKG}_${VERSION}_${ARCH}.deb" >/dev/null
rm -rf "$DIST/deb"

# ---------------------------------------------------------------- .tar.gz
TDIR="$DIST/${PKG}-${VERSION}-linux-x64"
mkdir -p "$TDIR/bundle" "$TDIR/share"
cp -a "$BUNDLE/." "$TDIR/bundle/"
cp "packaging/$ID.desktop" "packaging/$ID.svg" "packaging/$ID.policy" "$TDIR/share/"
install -m755 packaging/install.sh packaging/uninstall.sh "$TDIR/"
cp README.md LICENSE "$TDIR/"
tar --owner=0 --group=0 --numeric-owner -C "$DIST" -czf "$DIST/${PKG}-${VERSION}-linux-x64.tar.gz" "$(basename "$TDIR")"
rm -rf "$TDIR"

(cd "$DIST" && sha256sum ./*.deb ./*.tar.gz > SHA256SUMS)
echo
ls -lh "$DIST"
