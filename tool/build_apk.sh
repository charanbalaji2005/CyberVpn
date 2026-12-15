#!/usr/bin/env bash
# Build the APK on your own computer (needs Flutter + Android SDK + Java 17).
set -euo pipefail
cd "$(dirname "$0")/.."
flutter create --platforms=android --org com.cybervpn --project-name cybervpn .
python3 tool/prepare_android.py
flutter pub get
flutter build apk --release
cp build/app/outputs/flutter-apk/app-release.apk CyberVPN.apk
echo "Built $(pwd)/CyberVPN.apk"
