#!/usr/bin/env python3
import os
from pathlib import Path

raw = os.environ.get("GOOGLE_SERVICES_JSON")
if not raw:
    raise SystemExit("Missing GitHub Actions secret GOOGLE_SERVICES_JSON. Add the Firebase google-services.json contents as that secret.")
app_json = Path("android/app/google-services.json")
app_json.parent.mkdir(parents=True, exist_ok=True)
app_json.write_text(raw, encoding="utf-8")

root_gradle = Path("android/build.gradle")
app_gradle = Path("android/app/build.gradle")
if not root_gradle.exists() or not app_gradle.exists():
    raise SystemExit("Capacitor Android Gradle files were not generated.")
root = root_gradle.read_text(encoding="utf-8")
if "com.google.gms.google-services" not in root:
    if "plugins {" not in root:
        root = "plugins {\n    id 'com.google.gms.google-services' version '4.4.2' apply false\n}\n\n" + root
    else:
        root = root.replace("plugins {", "plugins {\n    id 'com.google.gms.google-services' version '4.4.2' apply false", 1)
    root_gradle.write_text(root, encoding="utf-8")
app = app_gradle.read_text(encoding="utf-8")
if "com.google.gms.google-services" not in app:
    if "plugins {" in app:
        app = app.replace("plugins {", "plugins {\n    id 'com.google.gms.google-services'", 1)
    else:
        app = "apply plugin: 'com.google.gms.google-services'\n" + app
    app_gradle.write_text(app, encoding="utf-8")
print("Firebase Android configuration installed.")
