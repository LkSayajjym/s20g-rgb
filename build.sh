#!/usr/bin/env bash
# Compila o app Flutter e o helper (root) e coloca o helper ao lado do executável.
set -euo pipefail
cd "$(dirname "$0")"

mode=${1:-release}
flutter pub get
mkdir -p build/helper
dart compile exe bin/s20g_helper.dart -o build/helper/s20g_helper
flutter build linux --"$mode"

bundle="build/linux/x64/$mode/bundle"
cp build/helper/s20g_helper "$bundle/"
echo
echo "Pronto: $bundle/s20g_rgb"
