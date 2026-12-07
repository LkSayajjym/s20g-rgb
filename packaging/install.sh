#!/usr/bin/env bash
# Instala o S20G RGB a partir do .tar.gz (mesmos caminhos do pacote .deb).
# Uso: sudo ./install.sh
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "Rode com sudo: sudo ./install.sh"; exit 1; }

ID=io.github.lksayajjym.s20g_rgb
rm -rf /opt/s20g-rgb
mkdir -p /opt/s20g-rgb
cp -a bundle/. /opt/s20g-rgb/
chmod 755 /opt/s20g-rgb/s20g_rgb /opt/s20g-rgb/s20g_helper
install -Dm644 "share/$ID.desktop" "/usr/share/applications/$ID.desktop"
install -Dm644 "share/$ID.svg" "/usr/share/icons/hicolor/scalable/apps/$ID.svg"
install -Dm644 "share/$ID.policy" "/usr/share/polkit-1/actions/$ID.policy"
ln -sf /opt/s20g-rgb/s20g_rgb /usr/bin/s20g-rgb

update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
echo "S20G RGB instalado. Procure por \"S20G RGB\" no menu de apps."
