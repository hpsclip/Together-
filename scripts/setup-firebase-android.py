#!/usr/bin/env python3
import os
from pathlib import Path

raw = os.environ.get("GOOGLE_SERVICES_JSON")
if not raw:
    print("Firebase config secret not set yet; APK will build without native FCM delivery.")
    raise SystemExit(0)

app_json = Path("android/app/google-services.json")
app_json.parent.mkdir(parents=True, exist_ok=True)
app_json.write_text(raw, encoding="utf-8")

root_gradle = Path("android/build.gradle")
app_gradle = Path("android/app/build.gradle")
if not root_gradle.exists() or not app_gradle.exists():
    raise SystemExit("Capacitor Android Gradle files were not generated.")

root = root_gradle.read_text(encoding="utf-8")
classpath = "classpath 'com.google.gms:google-services:4.4.2'"
if classpath not in root:
    buildscript = """buildscript {
    repositories {
        google()
        mavenCentral()
    }
    dependencies {
        classpath 'com.google.gms:google-services:4.4.2'
    }
}

"""
    root = buildscript + root
    root_gradle.write_text(root, encoding="utf-8")

app = app_gradle.read_text(encoding="utf-8")
plugin_id = "id 'com.google.gms.google-services'"
if "com.google.gms.google-services" not in app:
    if "plugins {" in app:
        app = app.replace("plugins {", "plugins {\\n    id 'com.google.gms.google-services'", 1)
    else:
        app = app + "\\napply plugin: 'com.google.gms.google-services'\\n"
    app_gradle.write_text(app, encoding="utf-8")

print("Firebase Android configuration installed.")
