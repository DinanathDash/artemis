#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# signed-feed-lab.sh [LAB_ID]: a Debug lab whose update key is a throwaway one, self-test group signedfeed against a
# loopback site serving the same one-item appcast signed, unsigned and changed after signing: once with SURequireSignedFeed
# set, then with it taken out, as a build without it reads the feeds. Never the real key or the live feed. Exits 1 on FAIL.
set -u
id=${1:-SF1} tree=${0:A:h:h}
cd $tree || exit 2
die() { echo "signed-feed-lab: $*" >&2; exit 1; }
[[ -z ${HEAVY_JOB_HELD:-} ]] || die "run directly, never inside heavy-job"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
app=".build/$id/Artemis $id.app" bid=dev.findles.Artemis.$id log=~/Library/Logs/Artemis/artemis-selftest-$id.log
work=$(mktemp -d) server=
site=$work/site
cleanup() {
  [[ -n $server ]] && kill $server 2>/dev/null
  rm -rf $work .build/$id tools/.perflab-fg-$id.sh
  [[ -n ${KEEP_LOG-} ]] && return
  defaults delete $bid 2>/dev/null
  rm -rf $log ~/Library/{WebKit,Caches,HTTPStorages,"Application Support"}/$bid ~/Library/Preferences/$bid.plist \
    ~/Library/"Saved Application State"/$bid.savedState
}
trap cleanup EXIT
defaults delete $bid 2>/dev/null

heavy-job "lab $id: build" env PERF_ID=$id PERF_CONFIG=Debug tools/perflab.sh >/dev/null || die "BUILD FAILED"
identity=$(cat "$(git rev-parse --path-format=absolute --git-common-dir)/../.signing-identity" 2>/dev/null || echo "Apple Development")
plist="$app/Contents/Info.plist"
keys=($(xcrun swift -e 'import CryptoKit; let k = Curve25519.Signing.PrivateKey(); print(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())'))
(( ${#keys} == 2 )) || die "no key"
print -n ${keys[1]} >$work/key
resign() {
  codesign --force --deep --options runtime --sign "$identity" --entitlements .build/$id/perf.entitlements --generate-entitlement-der "$app" ||
    die "re-sign failed"
}
/usr/libexec/PlistBuddy -c "Set :SUPublicEDKey ${keys[2]}" $plist || die "no update key in the build"

mkdir -p $site
cat >$site/unsigned.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Artemis</title>
    <item>
      <title>Artemis 99</title>
      <sparkle:version>999999</sparkle:version>
      <sparkle:shortVersionString>99</sparkle:shortVersionString>
      <enclosure url="http://127.0.0.1:9/Artemis.dmg" type="application/octet-stream" sparkle:edSignature="$(print -n x | base64)" length="1" />
    </item>
  </channel>
</rss>
XML
sign_update=.build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
cp $site/unsigned.xml $site/signed.xml
$sign_update --disable-signing-warning --ed-key-file $work/key $site/signed.xml >/dev/null || die "feed not signed"
grep -q "sparkle-signatures" $site/signed.xml || die "no signature in the feed"
sed 's/Artemis 99/Artemis 98/' $site/signed.xml >$site/tampered.xml
! $sign_update --verify --ed-key-file $work/key $site/tampered.xml 2>/dev/null || die "the changed feed still verifies"
port=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -I -m http.server $port --bind 127.0.0.1 --directory $site >/dev/null 2>&1 &
server=$!

fg=tools/.perflab-fg-$id.sh
sed 's/open -g -n/open -n/' tools/perflab.sh >$fg
exe="${PWD:A}/$app/Contents/MacOS/Artemis $id"
run='id=$1 fg=$2 log=$3 exe=$4 env=(${=5})
  fin-away || exit 75
  PERF_ID=$id bash $fg --run ARTEMIS_SELFTEST=signedfeed $env
  SECONDS=0
  until grep -q "^done" $log 2>/dev/null; do (( SECONDS < 300 )) || { echo "LAB TIMEOUT"; break; }; sleep 2; done
  sleep 3; kill $(pgrep -f "^$exe") 2>/dev/null; true'
typeset -A pass=(requires "the app takes a feed signed with its key" before "a build without the requirement reads")
for half in requires before; do
  if [[ $half == requires ]]; then
    /usr/libexec/PlistBuddy -c "Set :SURequireSignedFeed true" $plist 2>/dev/null ||
      /usr/libexec/PlistBuddy -c "Add :SURequireSignedFeed bool true" $plist || die "can't require a signed feed"
  else
    /usr/libexec/PlistBuddy -c "Delete :SURequireSignedFeed" $plist || die "can't take the requirement out"
  fi
  resign
  rm -f $log
  until fin-away --wait; heavy-job "lab $id: signed feed, $half" lockf -t 0 ~/.cache/artemis/foreground.lock \
    lockf -k -t 0 ~/.cache/artemis-ce-selftest.lock zsh -c $run _ $id $fg $log "$exe" "ARTEMIS_FEED_SITE=http://127.0.0.1:$port/"; (( $? != 75 )); do sleep 10; done
  grep -E '^(FAIL|pass|PASS)|passed, ' $log
  grep -q '^done' $log || die "$half did not finish"
  grep -q '^FAIL' $log && die "$half failed"
  grep -q "^PASS signed feed: ${pass[$half]}" $log || die "$half checked nothing"
done
true
