#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# nightly-lab.sh [LAB_ID]: a Debug lab packed as release.sh packs a nightly (zips hosted, none in the app, catalogue
# signed with sign_update) against a throwaway key, served from loopback, then self-test group nightlycatalogue over
# two launches. Variants beside the good site: nocatalogue, badsignature, expired, tampered, empty. Exits 1 on FAIL.
set -u
id=${1:-NC1} tree=${0:A:h:h:h}
cd $tree || exit 2
die() { echo "nightly-lab: $*" >&2; exit 1; }
[[ -z ${HEAVY_JOB_HELD:-} ]] || die "run directly, never inside heavy-job"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
app=".build/$id/Artemis $id.app" bid=dev.findles.Artemis.$id log=~/Library/Logs/Artemis/artemis-selftest-$id.log
work=$(mktemp -d) site=$work/site server=
cleanup() {
  [[ -n $server ]] && kill $server 2>/dev/null
  rm -rf $work .build/$id tools/.perflab-fg-$id.sh
  [[ -n ${KEEP_LOG-} ]] && return
  defaults delete $bid 2>/dev/null
  rm -rf $log ~/Library/{WebKit,Caches,HTTPStorages,"Application Support"}/$bid ~/Library/Preferences/$bid.plist \
    ~/Library/"Saved Application State"/$bid.savedState
}
trap cleanup EXIT

heavy-job "lab $id: build" env PERF_ID=$id PERF_CONFIG=Debug tools/perflab.sh >/dev/null || die "BUILD FAILED"
identity=$(cat "$(git rev-parse --path-format=absolute --git-common-dir)/../.signing-identity" 2>/dev/null || echo "Apple Development")
team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
ADDON_CHANNEL=nightly ADDON_TEAM=$team tools/addons/pack.sh "$app" .build/Build/Products/Debug $site/good "$identity" >/dev/null ||
  die "pack failed"
codesign --force --deep --options runtime --sign "$identity" --entitlements .build/$id/perf.entitlements --generate-entitlement-der "$app" ||
  die "re-sign failed"

# a throwaway Ed25519 key, as base64 of its seed (sign_update's key file) and of its public half
keys=($(xcrun swift -e 'import CryptoKit; let k = Curve25519.Signing.PrivateKey(); print(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())'))
(( ${#keys} == 2 )) || die "no key"
print -n ${keys[1]} >$work/key
sign_update=.build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
sign() {
  $sign_update --ed-key-file $work/key $1 |
    sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' >$1.sig
  [[ -s $1.sig ]] && $sign_update --verify --ed-key-file $work/key $1 "$(<$1.sig)" >/dev/null && cp $1.sig $1.addonsig ||
    die "${1:t} not signed"
}
cat=$site/good/catalogue-nightly.json
mv $site/good/addons.json $cat
sign $cat

zip=$(ls $site/good/devtools/*.zip)
for v in nocatalogue badsignature expired tampered; do cp -R $site/good $site/$v; done
rm $site/nocatalogue/catalogue-nightly.json*
# a newer serial re-pinning Developer tools elsewhere: under the good catalogue's signature, and signed but past its date
repin='import json,sys; c=json.load(open(sys.argv[1])); c["serial"]+=1; c["addons"]["devtools"]["ArtemisDevTools.zip"]["sha256"]="0"*64; c.update(json.loads(sys.argv[2])); open(sys.argv[1],"w").write(json.dumps(c,separators=(",",":")))'
python3 -I -c $repin $site/badsignature/catalogue-nightly.json '{}'
python3 -I -c $repin $site/expired/catalogue-nightly.json '{"expires":1}'
sign $site/expired/catalogue-nightly.json
python3 -I -c 'import sys; b=bytearray(open(sys.argv[1],"rb").read()); b[len(b)//2]^=1; open(sys.argv[1],"wb").write(b)' \
  $site/tampered/devtools/${zip:t}
# release.sh's publish gate: passes on what was packed, refuses a site whose catalogue lacks a plug-in the app pins
tools/addons/check-pins.sh "$app" $site/good nightly || die "the pin check refused a complete site"
for v in nocatalogue tampered; do
  ! tools/addons/check-pins.sh "$app" $site/$v nightly 2>/dev/null || die "the pin check passed $v"
done
for gone in capture intelligence; do
  mkdir $work/no$gone && cp -R $site/good/*(/) $work/no$gone/
  python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); del c["addons"][sys.argv[3]]; open(sys.argv[2],"w").write(json.dumps(c))' \
    $cat $work/no$gone/catalogue-nightly.json $gone
  refused=$(tools/addons/check-pins.sh "$app" $work/no$gone nightly 2>&1) && die "the pin check passed a catalogue without $gone"
  [[ $refused == *"$gone: the nightly catalogue doesn't pin"* && $refused != *"isn't hosted"* ]] ||
    die "the pin check refused a catalogue without $gone for another reason: $refused"
done
port=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -I -m http.server $port --bind 127.0.0.1 --directory $site >/dev/null 2>&1 &
server=$!

fg=tools/.perflab-fg-$id.sh
sed 's/open -g -n/open -n/' tools/perflab.sh >$fg
exe="${PWD:A}/$app/Contents/MacOS/Artemis $id"
run='id=$1 fg=$2 log=$3 exe=$4 env=(${=5})
  fin-away || exit 75
  rm -f $log
  PERF_ID=$id bash $fg --run ARTEMIS_SELFTEST=nightlycatalogue $env
  SECONDS=0
  until grep -q "^done" $log 2>/dev/null; do (( SECONDS < 600 )) || { echo "LAB TIMEOUT"; break; }; sleep 2; done
  sleep 3; pkill -f "^$exe"; true'
env="ARTEMIS_ADDON_SITE=http://127.0.0.1:$port/good/ ARTEMIS_ADDON_CHANNEL=nightly ARTEMIS_ADDON_KEY=${keys[2]}"
for half in 1 2; do
  until fin-away --wait; heavy-job "lab $id: nightly catalogue $half" lockf -t 0 ~/.cache/artemis/foreground.lock \
    lockf -k -t 0 ~/.cache/artemis-ce-selftest.lock zsh -c $run _ $id $fg $log "$exe" "$env"; (( $? != 75 )); do sleep 10; done
  grep -E '^(FAIL|pass|PASS|nightly)|passed, ' $log
  grep -q '^done' $log || die "half $half did not finish"
  grep -q '^FAIL' $log && die "half $half failed"
done
true
