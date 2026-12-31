#!/bin/bash
# 途中経過と結果を ci-output-* ブランチに置く
rm -rf /tmp/share && cp -r out /tmp/share && cd /tmp/share
git init -q -b out . && git add -A
git -c user.name=ci -c user.email=ci@users.noreply.github.com commit -qm "$1 of ${GITHUB_SHA} on ${OS}"
git push -qf "https://x-access-token:${TOKEN}@github.com/${GITHUB_REPOSITORY}" "out:ci-output-${OS}"
