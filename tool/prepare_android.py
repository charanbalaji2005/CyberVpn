#!/usr/bin/env python3
"""Patch the Gradle file that `flutter create` generated so the app can use
the official WireGuard engine. Idempotent; works with both the Kotlin DSL
(build.gradle.kts, Flutter >= 3.29) and the older Groovy build.gradle.

Run from the project root after:
    flutter create --platforms=android --org com.cybervpn --project-name cybervpn .
"""
import os
import re
import sys
from pathlib import Path

# Override with WG_TUNNEL_VERSION=... when a newer release is published.
WG_TUNNEL = "com.wireguard.android:tunnel:" + os.environ.get("WG_TUNNEL_VERSION", "1.0.20230706")
DESUGAR = "com.android.tools:desugar_jdk_libs:2.1.4"
MIN_SDK = 24
MARK = "// cybervpn: wireguard"


KTS_PROPS = """
// cybervpn: release signing from android/key.properties (if present)
val cybervpnKeyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
"""

KTS_SIGNING = """
    signingConfigs {
        create("cybervpnRelease") {
            if (cybervpnKeyProps.containsKey("storeFile")) {
                storeFile = file(cybervpnKeyProps.getProperty("storeFile"))
                storePassword = cybervpnKeyProps.getProperty("storePassword")
                keyAlias = cybervpnKeyProps.getProperty("keyAlias")
                keyPassword = cybervpnKeyProps.getProperty("keyPassword")
            }
        }
    }
"""

GROOVY_PROPS = """
// cybervpn: release signing from android/key.properties (if present)
def cybervpnKeyProps = new Properties()
def cybervpnKeyFile = rootProject.file("key.properties")
if (cybervpnKeyFile.exists()) { cybervpnKeyFile.withInputStream { cybervpnKeyProps.load(it) } }
"""

GROOVY_SIGNING = """
    signingConfigs {
        cybervpnRelease {
            if (cybervpnKeyProps.containsKey("storeFile")) {
                storeFile file(cybervpnKeyProps.getProperty("storeFile"))
                storePassword cybervpnKeyProps.getProperty("storePassword")
                keyAlias cybervpnKeyProps.getProperty("keyAlias")
                keyPassword cybervpnKeyProps.getProperty("keyPassword")
            }
        }
    }
"""


def patch_kts(s: str) -> str:
    # Written as an import because "java" alone means Gradle's java extension here.
    if "import java.util.Properties" not in s:
        s = "import java.util.Properties\n\n" + s
    # Release signing: use key.properties when present, else the debug key.
    s = re.sub(r"(?m)^android \{", KTS_PROPS.strip("\n") + "\n\nandroid {" + KTS_SIGNING.rstrip("\n"), s, count=1)
    s = re.sub(r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
               'signingConfig = if (cybervpnKeyProps.containsKey("storeFile")) '
               'signingConfigs.getByName("cybervpnRelease") else signingConfigs.getByName("debug")',
               s, count=1)
    s, n = re.subn(r"minSdk\s*=\s*[^\n]+", f"minSdk = {MIN_SDK}", s, count=1)
    if n == 0:
        s = s.replace("defaultConfig {", f"defaultConfig {{\n        minSdk = {MIN_SDK}", 1)
    if "isCoreLibraryDesugaringEnabled" not in s:
        if "compileOptions {" in s:
            s = s.replace("compileOptions {", "compileOptions {\n        isCoreLibraryDesugaringEnabled = true", 1)
        else:
            s = s.replace("android {", "android {\n    compileOptions {\n        isCoreLibraryDesugaringEnabled = true\n    }", 1)
    s = re.sub(r'(signingConfig = if \(cybervpnKeyProps[^\n]+)',
               r'\1\n            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")',
               s, count=1)
    s += (
        f"\n{MARK}\n"
        "dependencies {\n"
        f'    implementation("{WG_TUNNEL}")\n'
        f'    coreLibraryDesugaring("{DESUGAR}")\n'
        "}\n"
    )
    return s


def patch_groovy(s: str) -> str:
    s = re.sub(r"(?m)^android \{", GROOVY_PROPS.strip("\n") + "\n\nandroid {" + GROOVY_SIGNING.rstrip("\n"), s, count=1)
    s = re.sub(r"signingConfig\s*=?\s*signingConfigs\.debug",
               "signingConfig cybervpnKeyProps.containsKey('storeFile') ? signingConfigs.cybervpnRelease : signingConfigs.debug",
               s, count=1)
    s, n = re.subn(r"minSdk(?:Version)?\s*=?\s*[^\n]+", f"minSdkVersion {MIN_SDK}", s, count=1)
    if n == 0:
        s = s.replace("defaultConfig {", f"defaultConfig {{\n        minSdkVersion {MIN_SDK}", 1)
    if "coreLibraryDesugaringEnabled" not in s:
        if "compileOptions {" in s:
            s = s.replace("compileOptions {", "compileOptions {\n        coreLibraryDesugaringEnabled true", 1)
        else:
            s = s.replace("android {", "android {\n    compileOptions {\n        coreLibraryDesugaringEnabled true\n    }", 1)
    s = re.sub(r"(signingConfig cybervpnKeyProps[^\n]+)",
               r"\1\n            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'",
               s, count=1)
    s += (
        f"\n{MARK}\n"
        "dependencies {\n"
        f"    implementation '{WG_TUNNEL}'\n"
        f"    coreLibraryDesugaring '{DESUGAR}'\n"
        "}\n"
    )
    return s


def main() -> int:
    app = Path("android/app")
    kts, groovy = app / "build.gradle.kts", app / "build.gradle"
    target = kts if kts.exists() else groovy if groovy.exists() else None
    if target is None:
        print("android/app/build.gradle(.kts) not found — run `flutter create` first.")
        return 1
    s = target.read_text(encoding="utf-8")
    if MARK in s:
        print(f"{target} already patched.")
        return 0
    s = patch_kts(s) if target.suffix == ".kts" else patch_groovy(s)
    target.write_text(s, encoding="utf-8")
    for needle in (WG_TUNNEL, DESUGAR, f"{MIN_SDK}", "esugaringEnabled"):
        if needle not in s:
            print(f"Patch check failed: {needle!r} missing in {target}")
            return 1
    signed = (Path("android") / "key.properties").exists()
    print(f"Patched {target}: WireGuard tunnel, desugaring, minSdk {MIN_SDK}, "
          f"release signing = {'your key (android/key.properties)' if signed else 'debug key'}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
