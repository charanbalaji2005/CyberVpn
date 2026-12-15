# Build the APK on Windows (needs Flutter + Android SDK + Java 17 + Python 3).
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")
flutter create --platforms=android --org com.cybervpn --project-name cybervpn .
python tool/prepare_android.py
flutter pub get
flutter build apk --release
Copy-Item build/app/outputs/flutter-apk/app-release.apk CyberVPN.apk -Force
Write-Host "Built $(Get-Location)\CyberVPN.apk"
