#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# check-pins.sh APP SITE CHANNEL: fails unless every plug-in APP pins but doesn't carry is in
# SITE/catalogue-CHANNEL.json under the same hash, with its zip beside it. Run before an app build is published.
set -euo pipefail
APP=$1 SITE=$2 CHANNEL=$3
python3 -I - "$APP/Contents/Resources/Addons" "$SITE" "$CHANNEL" <<'PY'
import hashlib, json, os, sys
addons, site, channel = sys.argv[1:]
pins = json.load(open(f"{addons}/addons.json"))["addons"]
try:
    hosted = json.load(open(f"{site}/catalogue-{channel}.json"))["addons"]
except (OSError, ValueError, KeyError):
    hosted = {}
missing = []
for id, files in pins.items():
    for name, pin in files.items():
        stem, sha = name.removesuffix(".zip"), pin["sha256"]
        served = f"{stem}-{sha[:8]}.zip"
        if os.path.isfile(f"{addons}/{served}"):
            continue
        zip = f"{site}/{id}/{served}"
        if hosted.get(id, {}).get(name, {}).get("sha256") != sha:
            missing.append(f"{id}: the {channel} catalogue doesn't pin {served}")
        elif not os.path.isfile(zip) or hashlib.sha256(open(zip, "rb").read()).hexdigest() != sha:
            missing.append(f"{id}: {served} isn't hosted as pinned")
if missing:
    sys.exit("check-pins.sh: this build would ship without\n  " + "\n  ".join(missing))
PY
