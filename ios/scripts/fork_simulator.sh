#!/bin/bash
# Fork-only: starts the newest iPhone simulator of this Mac and prints its identifier.
set -euo pipefail
UDID=$(xcrun simctl list devices available -j | python3 -c "
import json,sys
d=json.load(sys.stdin)['devices']
best=[(k,x['name'],x['udid']) for k,v in d.items() if 'iOS' in k for x in v if x['name'] in ('iPhone 17','iPhone 17 Pro','iPhone 16')]
best.sort(key=lambda t:([int(n) for n in t[0].split('iOS-')[1].split('-')], t[1]=='iPhone 17'))
print(best[-1][2]); print(best[-1], file=sys.stderr)")
(xcrun simctl boot "$UDID" || true) >/dev/null 2>&1 &
echo "$UDID"
