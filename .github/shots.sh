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
DATA=$(xcrun simctl get_app_container "$ID" $B data)/Library/Caches
X=""; [ "$(uname -m)" = x86_64 ] && X="-tiny"       # Intel は描画が遅いので解像度を下げる
# アプリが知らせてくるまで待つ(最大150秒)
await() { for _ in $(seq 1 300); do [ -e "$DATA/demo-$1" ] && return; sleep 0.5; done; echo "no $1" >> out/launch.txt; }
run() { xcrun simctl terminate "$ID" $B >/dev/null 2>&1; rm -f "$DATA"/demo-*; echo "$(date -u +%T) $*" >> out/launch.txt; xcrun simctl launch "$ID" $B "$@" $X >> out/launch.txt 2>&1; await ready; }
share() { wait; bash .github/share.sh progress >/dev/null 2>&1; }
for v in bar casino beach; do run -demo $v -auto; sleep 8; shot ${v}1; share; done
run -demo bar -auto -texp -0.6; sleep 8; shot barX
run -demo casino -auto -texp -0.9; sleep 8; shot casinoX
run -demo beach -auto -texp 0.4; sleep 8; shot beachX; share
run; sleep 5; shot title; share
run -demo bar -emote; await emote; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do shot emote$i; sleep 0.7; done; share
run -demo beach -peek; sleep 10; shot peek
run -demo casino -screen lobby; sleep 5; shot lobby; share
wait
ls ~/Library/Logs/DiagnosticReports/*Animal* 2>/dev/null | head -2 | while read f; do head -c 9000 "$f" >> out/crash.txt; done
true
