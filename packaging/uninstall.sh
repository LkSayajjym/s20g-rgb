#!/usr/bin/env bash
# Remove o S20G RGB instalado pelo install.sh, incluindo o serviço de inicialização.
# Uso: sudo ./uninstall.sh
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Rode com sudo: sudo ./uninstall.sh"; exit 1; }

ID=io.github.lksayajjym.s20g_rgb
if dpkg-query -W -f='${Status}' s20g-rgb 2>/dev/null | grep -q 'install ok installed'; then
  echo "O S20G RGB foi instalado pelo .deb. Remova com: sudo apt remove s20g-rgb"
  exit 1
fi
if [ -f /etc/systemd/system/s20g-rgb.service ]; then
  systemctl disable s20g-rgb.service 2>/dev/null || true
  rm -f /etc/systemd/system/s20g-rgb.service
  systemctl daemon-reload 2>/dev/null || true
fi
rm -rf /opt/s20g-rgb /usr/local/lib/s20g-rgb /var/lib/s20g-rgb
rm -f /etc/s20g-rgb.json /usr/bin/s20g-rgb \
  "/usr/share/applications/$ID.desktop" \
  "/usr/share/icons/hicolor/scalable/apps/$ID.svg" \
  "/usr/share/polkit-1/actions/$ID.policy"

update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
echo "S20G RGB removido."
