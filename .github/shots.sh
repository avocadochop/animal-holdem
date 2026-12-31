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
shot() { xcrun simctl io "$ID" screenshot --type=png "out/$1.png" >/dev/null 2>&1; (sips -r 270 "out/$1.png" >/dev/null; sips -Z 1300 -s format jpeg -s formatOptions 82 "out/$1.png" --out "out/$1.jpg" >/dev/null; rm "out/$1.png") & }
run() { xcrun simctl terminate "$ID" $B >/dev/null 2>&1; xcrun simctl launch "$ID" $B "$@" >> out/launch.txt 2>&1; }
run; sleep 14; shot title
run -demo casino -screen lobby; sleep 9; shot lobby
run -demo bar -auto; sleep 13; shot bar1; sleep 12; shot bar2
run -demo bar -auto -tkey 0.12 -tfill 0.2; sleep 14; shot barB
run -demo bar -auto -tkey 0.35 -tfill 0.35 -twhite 2; sleep 14; shot barC
for v in casino beach; do run -demo $v -auto; sleep 13; shot ${v}1; sleep 14; shot ${v}2; done
run -demo bar -emote; sleep 11.2; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do shot emote$i; sleep 1; done
run -demo beach -peek; sleep 13; shot peek
wait
ls ~/Library/Logs/DiagnosticReports/*Animal* 2>/dev/null | head -2 | while read f; do head -c 9000 "$f" >> out/crash.txt; done
true
