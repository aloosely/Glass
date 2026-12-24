#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [[ -f Glass.ipa ]]; then
    exec python3 altstore.py
fi
if [[ ! -f .build/ReleaseKit/Glass.ipa ]]; then Scripts/package; fi
exec python3 Scripts/altstore.py
