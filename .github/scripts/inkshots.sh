#!/bin/bash
# Runs integration_test/fast_ink_test.dart on the emulator and takes a
# screenshot whenever the test prints INKSHOT_<name> (mid-stroke, after).
# No "isn't responding" pop-ups from the slow emulator over the screenshots.
adb shell settings put global hide_error_dialogs 1 || true
flutter test integration_test/fast_ink_test.dart -d emulator-5554 --reporter expanded > ink.txt 2>&1 &
pid=$!
taken=""
while kill -0 "$pid" 2>/dev/null; do
  for tag in MID AFTER; do
    if grep -q "INKSHOT_$tag" ink.txt && [[ "$taken" != *"$tag"* ]]; then
      adb exec-out screencap -p > "ink_$tag.png"
      taken="$taken $tag"
      echo "screenshot $tag"
    fi
  done
  sleep 0.3
done
wait "$pid"
code=$?
cat ink.txt
python3 -m pip install -q pillow > /dev/null 2>&1 || true
python3 .github/scripts/shot_report.py ink_MID.png ink_AFTER.png || true
exit $code
