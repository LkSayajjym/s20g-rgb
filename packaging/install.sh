#!/usr/bin/env bash
# Instala o S20G RGB a partir do .tar.gz (mesmos caminhos do pacote .deb).
# Uso: sudo ./install.sh
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -eq 0 ] || { echo "Rode com sudo: sudo ./install.sh"; exit 1; }

ID=io.github.lksayajjym.s20g_rgb
if dpkg-query -W -f='${Status}' s20g-rgb 2>/dev/null | grep -q 'install ok installed'; then
  echo "O pacote .deb s20g-rgb já está instalado. Remova-o antes (sudo apt remove s20g-rgb) ou use o .deb."
  exit 1
fi
rm -rf /opt/s20g-rgb
mkdir -p /opt/s20g-rgb
cp -a bundle/. /opt/s20g-rgb/
# O helper roda como root: nada em /opt pode continuar pertencendo ao usuário que extraiu o .tar.gz.
chown -R root:root /opt/s20g-rgb
chmod -R u=rwX,go=rX /opt/s20g-rgb
chmod 755 /opt/s20g-rgb/s20g_rgb /opt/s20g-rgb/s20g_helper
install -Dm644 "share/$ID.desktop" "/usr/share/applications/$ID.desktop"
install -Dm644 "share/$ID.svg" "/usr/share/icons/hicolor/scalable/apps/$ID.svg"
install -Dm644 "share/$ID.policy" "/usr/share/polkit-1/actions/$ID.policy"
ln -sf /opt/s20g-rgb/s20g_rgb /usr/bin/s20g-rgb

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

update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
echo "S20G RGB instalado. Procure por \"S20G RGB\" no menu de apps."
