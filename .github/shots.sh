#!/bin/bash
# シミュレータで各会場を起動して撮影する
APP=build/dd/Build/Products/Debug-iphonesimulator/AnimalHoldem.app
ID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
c=[(k,x) for k,v in d.items() if 'iOS' in k for x in v if x['name'].startswith('iPhone') and 'Pro' in x['name'] and 'Max' not in x['name']]
print(sorted(c,key=lambda t:t[0])[-1][1]['udid'])")
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" -b >/dev/null
xcrun simctl install "$ID" "$APP"
B=com.animalholdem.game
shot() { xcrun simctl io "$ID" screenshot --type=png "out/$1.png" >/dev/null 2>&1; sips -Z 1300 -s format jpeg -s formatOptions 80 "out/$1.png" --out "out/$1.jpg" >/dev/null; rm "out/$1.png"; }
run() { xcrun simctl terminate "$ID" $B >/dev/null 2>&1; xcrun simctl launch --stderr=/tmp/err.txt "$ID" $B "$@" >> out/launch.txt 2>&1; }
run; sleep 22; shot title
run -demo bar -screen lobby; sleep 12; shot lobby
for v in bar casino beach; do
  run -demo $v -auto; sleep 14; shot ${v}1; sleep 9; shot ${v}2; sleep 12; shot ${v}3
done
run -demo bar -peek; sleep 16; shot peek
xcrun simctl spawn "$ID" launchctl list | grep animalholdem >> out/launch.txt
ls ~/Library/Logs/DiagnosticReports/*Animal* 2>/dev/null | head -2 | while read f; do head -c 9000 "$f" >> out/crash.txt; done
true
