#!/bin/bash
# Сборка Android-версии Synergy Assist (APK)
set -euo pipefail
cd "$(dirname "$0")/android"
export JAVA_HOME="${JAVA_HOME:-$HOME/Library/Java/jdk-21.0.13.1+2/Contents/Home}"
./gradlew assembleRelease --offline -q
cp app/build/outputs/apk/release/app-release.apk "$HOME/Documents/Synergy Assist (Android).apk"
echo "готово: $HOME/Documents/Synergy Assist (Android).apk"
