#!/usr/bin/env bash
# run_steer.sh -- DOES A STICK STEER A CAR IN A MATCH?
#
# Nothing asked that until a real match was played: every rig compared the two
# consoles with each other, and two consoles in the attract demo, where the
# cars drive themselves and no stick does anything, agree perfectly. The first
# real match ran in that demo on both machines (PORTING.md 17).
#
# Three matches, no switch pressed by anybody, so each has to START ITSELF:
#   host   only the host's hands on its stick
#   guest  only the guest's
#   none   nobody's -- the control: with no hand on a stick no lane may change,
#          so a change in the other two is the stick's and not the game's own
#
# Verdict per console, from the per-tick state play.lua prints: the game left
# attract ($95 bit 7) on variation 3 ($94 & $C0 = $C0, $96 & $F8 = $B8), and the
# two lane cells ($9E, $A5) changed.
set -euo pipefail
cd "$(dirname "$0")/.."
SECS=${SECS:-40}
OUT=build/steer
mkdir -p "$OUT"
rc=0
for who in host guest none; do
    echo "== sticks: $who =="
    PLAY_STICKS=$who PLAY_NOSWITCH=1 RIG_LUA=play SECS=$SECS test/run_rig.sh \
        > "$OUT/rig-$who.log" 2>&1 || { echo "  FAIL the $who match itself failed"; tail -5 "$OUT/rig-$who.log"; rc=1; }
    cp build/rig/c1.out "$OUT/$who-c1.out"; cp build/rig/c2.out "$OUT/$who-c2.out"
    cp build/rig/relay.log "$OUT/$who-relay.log"
done
python3 - "$OUT" <<'PY' || rc=1
import re, sys
out = sys.argv[1]
def rows(path):
    r = []
    for ln in open(path, errors="replace"):
        m = re.match(r"^S (\d+) (\d+) ([0-9A-F]+)", ln)
        if m:
            h = m.group(3)
            r.append((int(m.group(1)), [int(h[i:i+2], 16) for i in range(0, len(h), 2)]))
    return r
# play.lua's S line: $81-$86, $94-$98, $9B-$9E, $A2-$A5, $AB, $B5-$BB, dots
I94, I95, I96, I9E, IA5 = 6, 7, 8, 14, 18
fails = []
def want(cond, what):
    print(("  ok   " if cond else "  FAIL ") + what)
    if not cond: fails.append(what)
lanes = {}
for who in ("host", "guest", "none"):
    print("== sticks: %s ==" % who)
    for n in (1, 2):
        r = rows("%s/%s-c%d.out" % (out, who, n))
        start = next((t for t, c in r if not c[I95] & 0x80), None)
        want(start is not None and start <= 60,
             "console %d: the match started itself (tick %s)" % (n, start))
        if start is None: continue
        c = dict(r)[start]
        want(c[I94] & 0xC0 == 0xC0 and c[I96] & 0xF8 == 0xB8,
             "console %d: on variation 3 ($94=$%02X $96=$%02X)" % (n, c[I94], c[I96]))
        after = [c for t, c in r if t >= start]
        ch = sum(1 for a, b in zip(after, after[1:]) if a[I9E] != b[I9E] or a[IA5] != b[IA5])
        lanes[(who, n)] = ch
        print("  ..   console %d: %d lane changes over %d ticks" % (n, ch, len(after)))
for who in ("host", "guest"):
    want(lanes.get((who, 1), 0) > 0 and lanes.get((who, 2), 0) > 0,
         "the %s's stick alone changed lanes, on both consoles" % who)
want(lanes.get(("none", 1), 1) == 0 and lanes.get(("none", 2), 1) == 0,
     "with no hand on a stick no lane changed -- the changes above are the sticks'")
print("STEER FAIL" if fails else "STEER PASS")
sys.exit(1 if fails else 0)
PY
exit $rc
