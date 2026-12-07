# Networked two-player Dodge 'Em on an Atari 2600, over FujiNet.
#
# Every target is a gate in the milestone ladder, and the order is the order
# they have to pass in: a rung that fails makes everything above it ambiguous.
#
#   make disasm       M0a DiStella over the dump, steered by tools/dodgem.cfg
#   make verify-org   M0b the split is the one descent finds, and it rebuilds
#                         to the cartridge byte for byte
#   make zp           M0c the zero-page census -- the gate that decides where
#                         the netcode's state can live at all
#   make echo         M1  the transaction latency, measured, before any porting
#   make dodgem       M2  the banked image, every changed byte declared
#   make ladder           all of it, in order
#
# Dodge 'Em is the first TRUE 4K game in this family and the first with NO
# free RAM. PORTING.md is the account; `make zp` is the measurement.

SHELL := /bin/bash
FUJI_FIRMWARE ?= $(HOME)/Workspace/fn-2600
VCS           ?= $(FUJI_FIRMWARE)/pico/atari-2600
SECS          ?= 40
DET_FRAMES    ?= 3000
FRAME_COUNT   ?= 1500
FRAME_COUNT_IN ?= 1800

.PHONY: all disasm verify-org defs zp phase anchors banks probe echo dodgem frames inputs slack stall det sim lobby session session-wait rig rig-hold rig-repair rig-late rig-lobbykey rig-steer rig-wan ladder clean relay-c relay-c-strict relay-c-asan server-diff

all: dodgem

# ---------------------------------------------------------------- M0a
# The disassembly itself. There is no published commented source for Dodge 'Em,
# so this project generates one: DiStella over the dump, steered by the
# code/data map in tools/dodgem.cfg. It is NOT checked in -- it is the game.
disasm:
	./build.sh disasm

# ---------------------------------------------------------------- M0b
# TWO claims, and only the second is a round trip.
#
# tools/checkmap.py walks the image by recursive descent from the reset vector
# and requires the declared code/data split to be the one it finds. That is not
# a formality: a run of data bytes disassembled as instructions re-encodes to
# exactly the bytes it came from, so the `cmp` cannot see a wrong split at all.
# Video Olympics' PORTING.md is the account of what that costs to discover the
# other way round.
verify-org:
	./build.sh verify-org

# ---------------------------------------------------------------- M0c
# The census, and the gate this port turns on. Dodge 'Em uses all 128 bytes of
# RAM, so "where does the netcode's state live" is the FIRST question and not a
# detail to settle once the transport works.
#
# It distinguishes SCRATCH (dead across the overscan band, so the network
# machine's working registers may live there) from PERSISTENT (never written by
# the game at all, so netcode state can outlive a frame there) -- and it is the
# persistent number that decides whether this port needs cartridge-side work.
# Expected to FAIL until the escalation in PORTING.md lands.
zp: verify-org
	./build.sh zp

# ---------------------------------------------------------------- M0d
# The bank map, COMPUTED. The tempting measurement is which address boundary
# the fewest branches cross; this is the one that matters, because a bank
# switch is a jump and everything between two switches -- every subroutine
# called, every table read -- has to be in one bank.
phase: verify-org
	./build.sh phase

# ---------------------------------------------------------------- M0e
# The 51 declared patch sites are where patches.py says they are. Anchored on
# addresses and opcodes rather than line numbers: rom/dodgem.asm is generated,
# so its line numbers move whenever tools/dodgem.cfg changes, and re-anchoring
# 51 sites by hand after every experiment is a cost with no benefit.
anchors: verify-org
	./build.sh anchors

# ---------------------------------------------------------------- M1
# What does one mailbox transaction cost, in video frames? Every latency
# number in this port hangs off that figure, and the family's rule is that it
# is MEASURED and not inherited -- the Intellivision ports believed a
# documented 30 Hz tick for years when it was 10.
#
# `make echo` needs a fujinet-pc and tools/latency_probe_server.py. Until it
# has actually been run HERE, nothing may quote a constant from a sibling.
probe: build/probe.bin
build/probe.bin: src/probe.asm src/dmcore.inc src/dmdefs.inc src/fujinet.inc src/vcs.inc build.sh
	./build.sh probe

echo: probe
	SECS=$(SECS) test/run_probe.sh

# ---------------------------------------------------------------- M2a
# The carve. Packing each bank's regions makes every cross-bank REFERENCE an
# undefined symbol, so the assembler enumerates the seams rather than leaving
# them to be found at run time as a jump into the middle of a table. It says
# nothing about a region that simply runs off its end into another bank, so
# dmbanks.py checks for those separately.
banks: phase
	./build.sh banks

# ---------------------------------------------------------------- M2
# The image: 7 banks of 2K plus the fixed half, 16384 bytes. Structural only
# so far -- the game still reads its own console -- so a split build must play
# EXACTLY like stock, which is what `make det` is for.
dodgem:
	./build.sh

# ---------------------------------------------------------------- M2b
# The split build plays EXACTLY like the 1980 cartridge. Per-frame checksums
# of the sim state, compared -- and required to change, because a gate that
# only measures agreement will pass two machines agreeing about nothing.
#
# It samples on CXCLR, which Dodge 'Em strobes once a frame at $F249, not on
# MAME's frame notifier: the notifier fires at a fixed point in emulated TIME
# and two builds are not at the same point in their frame when it does.
det: dodgem
	test/run_det.sh $(DET_FRAMES)

# ---------------------------------------------------------------- M2a
# Every frame the same length, and the same length as STOCK -- through five
# bank switches a frame. The number is learned from stock, not written down.
frames: dodgem
	test/run_frames.sh $(FRAME_COUNT)

# ---------------------------------------------------------------- M3
# The game reads no console port: every SWCHA/SWCHB/INPT4/INPT5 read comes
# from the shim, plus one deliberate live read of the B/W switch, which is a
# local preference and not on the wire.
#
# It DRIVES the game -- SELECT twice into the two-player variation, RESET to
# start, both sticks moving -- because sixteen of the twenty-four sites sit
# behind `BIT $94 / BVC` and never execute in attract. The state reached is
# asserted; a gate that passes in attract passes on nothing.
inputs: dodgem
	test/run_inputs.sh $(FRAME_COUNT_IN)

# ---------------------------------------------------------------- M4a
# The band the netcode runs in has the room it assumes. Dodge 'Em arms TIM64T
# twice a frame, so the harness tells the two bands apart by the VALUE armed
# ($28 vblank, $23 overscan) rather than by reading a PC, which inside a tap
# is not the instruction's anyway.
slack: dodgem
	test/run_slack.sh $(FRAME_COUNT_IN)

# ---------------------------------------------------------------- M5a
# The relay protocol, with no emulator anywhere -- two simulated consoles
# against a fresh server. It runs in about a second, so it is the one to run
# after every edit to server/.
sim:
	python3 tools/dm_client_sim.py

# The C relay. server/dodgem_relay_server.py stays canonical; this binary is a
# transliteration of it (Combat's, with this game's port, appkey, names and
# variation rule), and `make server-diff` is what keeps it honest. Every gate
# that starts a relay takes SERVER=c to run this one instead:
#
#   make relay-c && SERVER=c make sim lobby rig
#
relay-c:
	$(MAKE) -C server/c
relay-c-strict:
	$(MAKE) -C server/c strict
relay-c-asan:
	$(MAKE) -C server/c asan

# The differential: both relays through identical scripted scenarios, with
# every frame the clients receive and every line the servers log compared byte
# for byte. A non-empty diff is a bug in the C port.
server-diff: relay-c
	python3 tools/server_diff.py

# The Lobby registration contract, against a MOCK on an ephemeral port.
# NEVER production: this family has rewritten a machine-wide appkey by
# pointing a test at the real Lobby before now.
lobby:
	python3 tools/test_lobby_pub.py

# ---------------------------------------------------------------- M4
# A stalled frame stalls the SIMULATION and not the PICTURE. Built twice --
# once normally, once with DMSTALLT=1, which stalls every other tick with no
# network involved -- so this measures the mechanism the transport will rest
# on rather than the transport.
stall: dodgem
	test/run_stall.sh $(FRAME_COUNT_IN)

# ---------------------------------------------------------------- M5
# One console, a real socket, a real HELLO. It cannot pair -- that takes two --
# so what it proves is that the appkey fallback, the path buffer, the N: open
# and the handshake all work, which separates "the socket works" from "two
# consoles agree" and makes the second much cheaper to debug.
session: dodgem
	SECS=$(SECS) test/run_sess.sh

# ...and the screen a player waits at. One console cannot pair, so after the
# boot every frame is WAITING FOR / AN OPPONENT, and every one of them has to
# be the length stock measures: a player may sit here for minutes.
session-wait: frames
	SECS=25 SESS_LUA=frames FRAME_SKIP=60 FRAME_COUNT=900 test/run_sess.sh

# ---------------------------------------------------------------- M6
# Two consoles, two fujinet-pc, one relay, one match. The first gate that
# exercises the transport and the mixer at all -- everything below it proves
# the un-networked path is untouched and that one console reaches a relay.
#
# The verdict is inline and it asserts more than agreement: two machines that
# agree about nothing agree perfectly (Combat 4.18), so it also requires both
# to have REACHED the snapshot tick and to have run hundreds of them.
rig: dodgem
	SECS=$(SECS) test/run_rig.sh

# TWO PEOPLE DO NOT ARRIVE IN THE SAME SECOND, AND A REAL CART DOES NOT ANSWER
# INSIDE THE COMMIT. Console 2 starts twenty seconds after console 1, the way
# two players picking the room from the Lobby really turn up, and every reply
# is held back 4 ms the way a cartridge's round trip to its ESP32 holds it.
#
# The pairing wait counted its polls in Y, which FNGO spins on. MAME's cart
# answers at once, so FNGO came back with Y=0 every time and the wait never
# ended; any reply between ~3 and ~6 ms comes back with Y=$FF, and the console
# gave up after ONE poll -- played alone, and left its socket open for the
# relay to pair the next arrival with. Every rig passed it.
rig-late: dodgem
	SECS=$(SECS) RIG_LATE=20 CARTLAG_US=4000 test/run_rig.sh

# THE LOBBY'S PATH. The Lobby writes the room's URL to appkey 27 as a bare
# "TCP://host:port/" and boots the ROM; the console OPENs it as it stands. The
# rig builds with a dead fallback endpoint, so a pass can only have come
# through the key.
rig-lobbykey: dodgem
	SECS=$(SECS) RIG_LOBBYKEY=1 test/run_rig.sh

# ...with SELECT held down for the whole run: the variation must walk
# identically on both consoles, which it can only do if it is on the wire.
rig-hold: dodgem
	SECS=$(SECS) RIG_HOLD=select test/run_rig.sh

# ...and the one that asserts the OPPOSITE of every other gate: console 1 is
# built to corrupt its own checksum for eight ticks, so the relay MUST see
# mismatches -- and they must stop.
rig-repair: dodgem
	SECS=$(SECS) DMRSYT=60 RIG_LUA=play test/run_rig.sh

# DO THE SHADOWS MEAN WHAT THE GAME THINKS? `make inputs` proves every read
# comes from the shim; this proves the shim hands back a faithful SWCHB, with
# RESET and SELECT at the bits the hardware puts them at and reachable by a
# press. Nothing asserted that, and for a while neither switch worked at all.
rig-switch: dodgem
	SECS=$(SECS) RIG_LUA=switch test/run_rig.sh

# A MATCH OVER AN INTERNET. netem puts 20 +- 3 ms on the relay's port each way
# -- the 41 ms round trip measured from here to fujinet.online -- and every
# cartridge reply is held 8 ms, the way a real cart's trip to its ESP32 holds
# it. Both consoles have to run at 99% of full speed or better from the 32nd
# tick on, in sync. MAME
# answers inside the commit and the rigs ran on localhost, so every one of them
# passed a ROM that paused on a rhythm on the first real match (PORTING.md 17).
#
# And the FujiNets turn Nagle off, as every cart since firmware #2568 does: the
# default fujinet-pc predates it, and with Nagle on, each small WRITE waits on
# the last one's ACK across that same internet. WAN_FNPC is a build with the
# #2568 patch; without it this gate measures a cartridge nobody has.
WAN_NETEM ?= delay 20ms 3ms
WAN_LAG   ?= 8000
WAN_FNPC  ?= $(HOME)/Workspace/fnpc-nodelay/build/dist
rig-wan: dodgem
	SECS=60 FNPC_DIST=$(WAN_FNPC) RIG_NETEM="$(WAN_NETEM)" CARTLAG_US=$(WAN_LAG) \
	    RIG_LUA=play PLAY_NOSWITCH=1 RIG_MINSPEED=99 test/run_rig.sh

# DOES A STICK STEER A CAR? Three matches with nobody touching a switch --
# host's stick only, guest's only, nobody's -- and each must start ITSELF on
# variation 3 and change lanes exactly when a hand is on a stick. Every gate
# above compares the consoles with each other, and two consoles in the attract
# demo, where no stick does anything, agree perfectly: the first real match ran
# there on both machines (PORTING.md 17).
rig-steer: dodgem
	SECS=$(SECS) test/run_steer.sh

# THE RASTER, IN A MATCH. `make frames` runs one console with no relay, so the
# netcode never runs and the gate measures a build without the thing it is
# meant to be measuring. This one asserts the same claim against two consoles
# that are actually paired, and it needs stock's own line count -- hence the
# dependency on frames rather than on dodgem.
rig-frames: frames
	SECS=$(SECS) RIG_LUA=frames FRAME_COUNT=900 test/run_rig.sh

# ...with both players' hands on the stick, on deliberately DIFFERENT
# schedules: a rig where both consoles press the same thing at the same time
# cannot tell a mixer that swaps the nibbles from one that drops them.
rig-play: dodgem
	SECS=$(SECS) RIG_LUA=play test/run_rig.sh

# The interception proof IN A MATCH, which is the half `make inputs` cannot
# reach on its own: locally every read comes from DMLOC0, and in a match every
# read must come from DMCAP and DMLOC0 must not run at all.
rig-inputs: dodgem
	SECS=$(SECS) RIG_LUA=inputs test/run_rig.sh

ladder: defs verify-org zp phase anchors banks probe dodgem frames inputs slack stall det sim lobby session session-wait rig rig-late rig-lobbykey rig-steer rig-wan rig-switch rig-frames rig-play

defs:
	./build.sh defs

# Not a gate -- the thing the gates are for. Two windows, paired, playing.
# It runs on its OWN BoIP ports and its own build/play tree so a rig teardown
# cannot reach into it, and refuses to start without a DISPLAY rather than
# opening two windows nobody can see.
play: dodgem
	test/run_play.sh

stop:
	test/stop.sh

clean:
	rm -f build/*.p build/*.lst build/*.bin build/*.inc build/*.asm
