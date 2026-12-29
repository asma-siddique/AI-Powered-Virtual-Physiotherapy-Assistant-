#!/usr/bin/env bash
# Runs integration_test/ on the Android phone or emulator that is connected:
# the real camera, pose tracker, speech and notifications.
#
#   tool/emulator_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# Installed with every permission given, because nobody is there to answer
# Android's questions; the test run then installs over it and keeps them.
apk=build/app/outputs/flutter-apk/app-debug.apk
[ -f "$apk" ] || flutter build apk --debug
adb install -r -g "$apk"
adb logcat -c || true

status=0
flutter test integration_test/phone_test.dart 2>&1 | tee test.log || status=$?
adb logcat -d > device.log || true
exit "$status"
