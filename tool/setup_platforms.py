#!/usr/bin/env python3
"""Creates the android/ and ios/ project folders with `flutter create` and
applies the settings Pocket Decisions needs. Safe to run more than once.

Usage (from the project folder):  python3 tool/setup_platforms.py
"""
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP_NAME = "Pocket Decisions"
ORG = "io.github.saullocastro"


def main() -> None:
    flutter = shutil.which("flutter")
    if not flutter:
        sys.exit("flutter was not found on PATH. Install Flutter first: https://docs.flutter.dev/get-started/install")

    # flutter create only adds missing files; it leaves lib/, pubspec.yaml etc.
    # alone. Its sample test is for its sample app.
    sample = ROOT / "test/widget_test.dart"
    ours = sample.exists()
    # But it takes the newest library versions that pubspec.yaml allows: keep
    # those in pubspec.lock, which are the ones that were tested.
    lock = ROOT / "pubspec.lock"
    versions = lock.read_bytes()
    try:
        subprocess.run(
            [flutter, "create", ".", "--project-name", "pocket_decisions", "--org", ORG,
             "--platforms", "android,ios"],
            cwd=ROOT,
            check=True,
        )
    finally:
        lock.write_bytes(versions)
    if not ours:
        sample.unlink(missing_ok=True)

    # Android: release builds need the INTERNET permission (debug builds get it
    # automatically, which hides the problem until you build a release APK).
    manifest = ROOT / "android/app/src/main/AndroidManifest.xml"
    text = manifest.read_text(encoding="utf-8")
    # The app lock needs USE_BIOMETRIC.
    for permission in ("INTERNET", "USE_BIOMETRIC"):
        if f"android.permission.{permission}" not in text:
            text = re.sub(
                r"(<manifest[^>]*>)",
                rf'\1\n    <uses-permission android:name="android.permission.{permission}"/>',
                text,
                count=1,
            )
    text = re.sub(r'android:label="[^"]*"', f'android:label="{APP_NAME}"', text, count=1)
    # Keep the (encrypted) hosts and keys out of Google backups: the key
    # that decrypts them stays in this phone's Keystore anyway.
    if "android:allowBackup" not in text:
        text = text.replace("<application", '<application\n        android:allowBackup="false"', 1)
    manifest.write_text(text, encoding="utf-8")
    print("Patched", manifest.relative_to(ROOT))

    # The app lock (local_auth) needs a FragmentActivity, and an AppCompat
    # theme on Android 8 and older.
    activity = ROOT / "android/app/src/main/kotlin/io/github/saullocastro/pocket_decisions/MainActivity.kt"
    text = activity.read_text(encoding="utf-8").replace("FlutterActivity", "FlutterFragmentActivity")
    if text.count("FlutterFragmentActivity") != 2:
        sys.exit(f"Unexpected {activity.relative_to(ROOT)}: update setup_platforms.py")
    # The list of recent apps would show questions with the app locked.
    if "setRecentsScreenshotEnabled" not in text:
        text = re.sub(r"class MainActivity *: *FlutterFragmentActivity\(\)\s*(\{\s*\})?\s*$", '''class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (android.os.Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
    }
}
''', text)
        if "setRecentsScreenshotEnabled" not in text:
            sys.exit(f"Unexpected {activity.relative_to(ROOT)}: update setup_platforms.py")
    activity.write_text(text, encoding="utf-8")
    for styles in ROOT.glob("android/app/src/main/res/values*/styles.xml"):
        text, n = re.subn(r'(<style name="LaunchTheme" parent=")[^"]*"', r'\1Theme.AppCompat.DayNight.NoActionBar"',
                          styles.read_text(encoding="utf-8"))
        if n != 1:
            sys.exit(f"Unexpected {styles.relative_to(ROOT)}: update setup_platforms.py")
        styles.write_text(text, encoding="utf-8")
    print("Patched", activity.relative_to(ROOT), "and the launch theme")

    # Android release signing: a stable key from the environment (the CI
    # secrets), so an update installs over the previous version. Without it,
    # the debug key of the machine that builds (a new one on each CI run).
    gradle = ROOT / "android/app/build.gradle.kts"
    text = gradle.read_text(encoding="utf-8")
    if "POCKET_DECISIONS_KEYSTORE" not in text:
        debug = 'signingConfig = signingConfigs.getByName("debug")'
        if text.count(debug) != 1 or text.count("\n    buildTypes {") != 1:
            sys.exit(f"Unexpected {gradle.relative_to(ROOT)}: update the signing patch in setup_platforms.py")
        text = text.replace(
            "\n    buildTypes {",
            """
    signingConfigs {
        create("release") {
            System.getenv("POCKET_DECISIONS_KEYSTORE")?.let {
                storeFile = file(it)
                storePassword = System.getenv("POCKET_DECISIONS_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("POCKET_DECISIONS_KEY_ALIAS")
                keyPassword = System.getenv("POCKET_DECISIONS_KEY_PASSWORD")
            }
        }
    }

    buildTypes {""",
        )
        text = text.replace(
            debug,
            """signingConfig = when {
                System.getenv("POCKET_DECISIONS_KEYSTORE") != null -> signingConfigs.getByName("release")
                else -> signingConfigs.getByName("debug")
            }""",
        )
    # The notifications (flutter_local_notifications) need a newer SDK to
    # build with, and newer Java classes on older phones.
    if "coreLibraryDesugaring" not in text:
        for old, new in (
            ("compileSdk = flutter.compileSdkVersion", "compileSdk = maxOf(37, flutter.compileSdkVersion)"),
            ("    compileOptions {\n", "    compileOptions {\n        isCoreLibraryDesugaringEnabled = true\n"),
        ):
            if text.count(old) != 1:
                sys.exit(f"Unexpected {gradle.relative_to(ROOT)}: update setup_platforms.py")
            text = text.replace(old, new)
        text += '\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")\n}\n'
    gradle.write_text(text, encoding="utf-8")
    print("Patched", gradle.relative_to(ROOT))

    # The small icon of the notification. It is only known by its name, so it
    # has to be kept from being left out as unused.
    res = ROOT / "android/app/src/main/res"
    for folder in ("drawable-xxxhdpi", "raw"):
        (res / folder).mkdir(exist_ok=True)
    shutil.copy(ROOT / "assets/icon/notice.png", res / "drawable-xxxhdpi/ic_notice.png")
    (res / "raw/keep.xml").write_text('''<?xml version="1.0" encoding="utf-8"?>
<resources xmlns:tools="http://schemas.android.com/tools" tools:keep="@drawable/ic_notice" />
''', encoding="utf-8")

    # iOS: display name, and the message shown when iOS asks for permission to
    # reach devices on the local network (e.g. a server at 192.168.x.x).
    plist_path = ROOT / "ios/Runner/Info.plist"
    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    plist["CFBundleDisplayName"] = APP_NAME
    plist.setdefault(
        "NSLocalNetworkUsageDescription",
        "Pocket Decisions reaches your computers on your local network.",
    )
    plist.setdefault("NSFaceIDUsageDescription", "To make sure that it is you who answers.")
    # SSH uses only standard encryption, which is exempt from US export filings.
    plist.setdefault("ITSAppUsesNonExemptEncryption", False)
    with plist_path.open("wb") as f:
        plistlib.dump(plist, f)
    print("Patched", plist_path.relative_to(ROOT))

    # The app icon, from assets/icon (settings in pubspec.yaml).
    dart = pathlib.Path(flutter).resolve().parent / "dart"
    subprocess.run([str(dart), "run", "flutter_launcher_icons"], cwd=ROOT, check=True)

    print("\nDone. Next: flutter pub get, then flutter run (or flutter build apk).")


if __name__ == "__main__":
    main()
