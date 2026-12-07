# Porting Dodge 'Em to network play

The sibling documents are [`fujinet-2600-combat/PORTING.md`][cb], which is the
doctrine, [`fujinet-2600-video-olympics/PORTING.md`][vo],
[`fujinet-2600-dragster/PORTING.md`][dg] and
[`fujinet-2600-tennis/PORTING.md`][tn]. All four are assumed: everything they
say about the mailbox, the arm-then-commit rule, the sequence number coming
from the cartridge and not from RAM, the immutability of a sent record and the
shape of the gates is still true and is not repeated here.

[cb]: ../fujinet-2600-combat/PORTING.md
[vo]: ../fujinet-2600-video-olympics/PORTING.md
[dg]: ../fujinet-2600-dragster/PORTING.md
[tn]: ../fujinet-2600-tennis/PORTING.md

This document is what is new. Two things are, and both are firsts for the
family:

**Dodge 'Em is a true 4K game.** Combat, Video Olympics, Dragster and Tennis
were all 2K and fit one bank with room left over for the netcode to live in
the holes. This one is 3426 bytes of code and 466 of data.

**Dodge 'Em has no free RAM.** Not "very little". None.

---

## 1. The measurements, before any porting

### 1.1 The disassembly is exact, and says so

`tools/dodgem.cfg` is two lines:

```
ORG F000
DATA FD62 FFFF
```

`make verify-org` makes two claims and only the second is a round trip.
`tools/checkmap.py` walks the image by recursive descent from the reset vector
and requires the declared split to be the one it finds; then the generated
source is assembled and `cmp`'d against the dump.

```
checkmap: 1725 instructions, 3426 code bytes, 670 data bytes
checkmap: reset $F000; no JMP (ind), no BRK
checkmap: PASS -- the declared split is the one descent finds
verify-org: byte-identical (4096 bytes)
```

Both halves matter and Tennis §5 says why the `cmp` alone does not: *a run of
data bytes disassembled as instructions re-encodes to exactly the bytes it came
from*, so the round trip cannot see a wrong split at all.

Two findings from the descent are load-bearing later:

- **No `JMP (ind)` and no RTS-dispatch.** The descent is therefore EXACT and
  not a lower bound, which is what makes the bank-split analysis in §3
  trustworthy. Video Olympics §3.2 had the opposite problem.
- **No `BRK`, and the IRQ/NMI vectors are `$0000`.** Video Olympics §3.1 found
  `BRK` used as a two-byte subroutine call with a live IRQ handler — *"before
  banking a ROM, find out what its IRQ and NMI vectors are for"*. Here they are
  for nothing, so the fixed tail has one entry point to own rather than two.
  `checkmap.py` asserts it rather than leaving it as a note.

`checkmap.py` was extended to take the window from the image SIZE rather than
hardcoding `$F000-$F7FF`. A 2048-byte dump sits at `$F800` and a 4096-byte one
at `$F000`, and the reset vector is at the top of whichever it is; inheriting
the sibling constant reads the vector out of the middle of the game.

### 1.2 Zero page: all 128 bytes, and the census that proves it

`make zp` is a new gate. It exists because the family's own `recon.py` reports
a free upper bound of **69 cells** here, and the true figure is **zero** — the
same over-count that printed 62 for Combat where the truth was 26.

Two things make the naive answer wrong, and `tools/zpmap.py` now handles both
rather than leaving them to the reader:

- **Every indexed base is BOUNDED.** `LDA $C3,X` under `LDX #$08` touches nine
  cells, and a scan that records the operand byte alone reports eight of them
  as free. The tool walks back from each access to the instruction that last
  loaded its index. Forty-two sites take their index from memory rather than an
  immediate — the kernel's `LDX $A9`, `LFD14`'s X live from its caller — and
  each of those is named in a `HAND` table with what bounds it, in the spirit
  of Dragster's `dgmap.py`: the single place the map is written down. **A site
  that is neither auto-bounded nor named is a hard failure**, so the table
  cannot silently rot.
- **The cold clear is excluded.** `$F0D1` is `STA VSYNC,X` inside
  `LDX #$FF / TXS / INX / TXA / … / INX / BNE`, so it sweeps `$00-$FF` — every
  TIA register and all 128 bytes of RAM. Counting it as a use attributes every
  cell in the machine to the cold phase and says nothing. It is reported apart,
  because it is also the hazard all four siblings hit (Combat §4.12, VO §3.4,
  Dragster §3.4, Tennis §2.6). **It reaches the reset VECTOR only, not the
  RESET SWITCH**, which on this console is a RIOT bit the program polls at
  `$F162` — so netcode state set up after cold start survives a player pressing
  RESET. That is asserted, not assumed.

The map:

| range | bytes | what |
|---|---|---|
| `$80-$AB` | 44 | game variables |
| `$AC-$B4` | 9 | per-row dot bitmap, EOR'd at four sites |
| `$B5-$BB` | 7 | player A's saved state block |
| `$BC-$C2` | 7 | player B's saved state block |
| `$C3-$F8` | 54 | six playfield streams × 9 rows |
| `$F9` | 1 | never touched |
| `$FA-$FF` | 6 | stack — measured, not assumed (§1.3) |

121 + 1 + 6 = 128.

### 1.3 What "free" actually had to mean

The first version of this gate asked the wrong question, and the wrong question
had a comfortable answer. It reported the cells dead across the overscan band —
nineteen of them, including the twelve score pointers at `$88-$93` — and that
looks like plenty until you ask what the netcode would keep there.

There are two kinds of netcode cell and only one of them fits:

- **SCRATCH** is born and dies inside one overscan band: the network machine's
  working registers. It needs a cell the game does not touch *during* that band.
  Nineteen are available.
- **PERSISTENT** must survive from one overscan band to the *next*: the tick,
  the sequence, the four input shadows, the delay ring. It needs a cell the
  game **never writes at all** — because anything the game writes in vblank or
  the kernel lands squarely between two overscan bands and wipes it.

Dodge 'Em does its scoring in VBLANK (`LF228: JSR LF859`, the dot-collision and
digit-pointer advance) and its movement in overscan. So `$88-$93` are dead
across the band and useless anyway: the kernel and vblank rewrite them every
frame.

The stack floor is measured. The deepest JSR chain from any of the four phase
entries is **6 bytes**, so the stack is `$FA-$FF` and `$F9` is the one cell
below it that the game never writes.

```
VERDICT: the netcode needs 16 bytes of PERSISTENT state (dmdefs.inc).
         1 are available below the stack floor: $F9.
         FAIL -- short by 15.
```

**The rule, for the next port:** *a cell that is dead when your code runs is not
the same as a cell your code may keep something in. Ask which of the two you
need before you count.*

---

## 2. Why there is no in-console answer

Before escalating, the alternatives were worked through, because escalation
means touching three other repositories:

- **Compose the input byte on the relay** so the console reads a mixed `SWCHA`
  straight out of the reply window and needs no shadows. Refused: it makes the
  console depend on the network for *its own stick*, and Combat §4.13's rule is
  that a cartridge with no server is still a Dodge 'Em cartridge.
- **Recompute the shadows every frame** from the local ring and the reply
  window instead of storing them. The ring is still RAM, and the recomputed
  value still has to be *somewhere* the twenty-four patch sites can read it in
  vblank and in the kernel. Circular.
- **Keep state in the cartridge's path buffers** and read it back with
  `FN_BLIT_PATH`. The buffers are write-only from the console and the blit
  renders *glyphs*, so recovering a byte needs the font to be injective over
  0-255. It is not — `fuji_mailbox.h` records three glyph pairs that were
  bit-identical and had to be redrawn.
- **Store bytes as hex digit pairs** in text cells and decode the plane bits
  back. The sixteen hex glyphs *are* distinguishable, so this one works — and
  costs a blit to write and five scanlines of bit-decoding to read, per byte,
  per frame. Fine for a cold value; impossible for the tick and the shadows.

So the escalation is not a shortcut taken early. It is the only thing left.

---

## 3. The bank split, which is the one piece of good news

Scanning every 8-byte boundary in the code region for control transfers that
cross it — branches cannot be trampolined, `JSR`/`JMP` can:

| split | cross-boundary branches | cross-boundary jumps |
|---|---|---|
| `$F800` (the naive midpoint) | **10** | 34 |
| **`$F5A0`** | **0** | 12 |
| **`$FC48`** | **0** | 6 |

The game divides into three banks at `$F5A0` and `$FC48` with **no duplicated
code at all** — 1440 / 1704 / 748 bytes — and 18 cross-bank jumps to route
through one parameterised `DMGOTO` in the fixed tail. That is the opposite of
Dragster §4, where `StageRace` jumped into the middle of `PositionSprites` and
72 bytes had to be carried in both banks.

Choosing 16384 bytes rather than 8192 is what makes it affordable: the split
points are picked where the code actually divides, not where the arithmetic
forces them. *Worth doing early in the next port:* compute the cross-bank
reference set for every candidate boundary before choosing one, not after.

Tables are duplicated into each bank that reads them — a bank that is not
mapped cannot be read — costing about 416 bytes against 466 of original data.

---

## 4. The hazard with no sibling precedent

Dodge 'Em's data occupies `$FD62-$FF33`. Rebased into the cartridge window,
**all of it lands on pages the cartridge owns**:

```
$FD62-$FD7F  ->  $1D62-$1D7F   control page: a read arms a register
$FD80-$FDEF  ->  $1D80-$1DEF   control page: *** A READ SWITCHES THE BANK ***
$FDF0-$FDFF  ->  $1DF0-$1DFF   control page: blit / path / arm / swap / commit
$FE00-$FEFF  ->  $1E00-$1EFF   TX stream, write-only, never readable
$FF00-$FF33  ->  $1F00-$1F33   status, claim, fixed tail
```

The ~35 absolute references re-point themselves once the tables carry labels.
The danger is the **12 hardcoded pointer high bytes** — `LDA #$FE / STA $A1`
and its siblings — feeding `LDA ($A0),Y`, `LDA ($A7),Y` and `LDA ($88),Y` …
`LDA ($92),Y` in the kernel, because a computed pointer is invisible to static
analysis and `checkrom.py` cannot see it.

Miss one and the failure is not a wrong picture. A stray read of `$1E**`
corrupts a transaction in flight; a stray read of `$1D80-$1DEF` **switches the
bank out from under the running kernel** — and `$FD80-$FDEF` is 112 bytes of
live sprite data reached through exactly those pointers.

Tennis §2.5 is the nearest precedent and it is a mild one: its out-of-bounds
`LDA ($B2),Y` merely landed on a text plane. `make mailbox` is the gate, and it
has to run under `rig-play` rather than `det`, because the sprite pointers
advance with the score and a run where nobody scores never reaches the table
entries that matter.

---

## 5. The escalation, and what it actually needed

`make zp` failed by 15 cells, so the escalation fired. Two things about it are
worth writing down, because the obvious version of it does not work.

### 5.1 There was no way to write a text plane

The planes at `$1800-$1AFF` are the only cartridge memory a 2600 client can
both write and **read back** (`lda $1800,y`), which makes them the only place a
console out of RAM can keep a variable. But before this port, **the console
could not put a byte there.** The write paths were `FN_HOT_TROW`/`TCHR`/`TEND`,
which render *glyphs*, and the blit port, whose source is the reply window —
server data, not console data. Neither can store a byte the console computed.

The routes that avoid new firmware were all tried on paper first:

- **Compose the input byte on the relay.** Refused: it makes the console
  depend on the network for *its own stick*, and Combat §4.13's rule is that a
  cartridge with no server is still a Dodge 'Em cartridge.
- **Round-trip the state through the relay** and `FN_BLIT_RAW` it back out of
  the reply window into a plane. This works, and for state that changes a few
  times a minute it is the right answer with no firmware change at all. It does
  not work for the dot bitmap, which changes whenever a dot is eaten.
- **Keep state in the path buffers**, read back with `FN_BLIT_PATH`. The
  buffers are write-only and the blit renders glyphs, so recovering a byte
  needs the font to be injective over 0-255. It is not; `fuji_mailbox.h`
  records three glyph pairs that were bit-identical and had to be redrawn.
- **Store bytes as hex digit pairs** and decode the plane bits back. The
  sixteen hex glyphs *are* distinguishable, so this one works — and costs a
  blit to write and five scanlines of bit-decoding to read, per byte, per
  frame. Fine for a cold value; impossible for a tick.

So one new transform was added to the cartridge firmware:

```c
#define FN_BLIT_POKE     14       /* plane[dst] = the low byte of src        */
```

It composes nothing, which is the point. It is bounded to the planes rather
than to the window — a client that could reach `$1B00` or `$1F00` would corrupt
the mailbox it is talking through, and the symptom would be a failed
transaction rather than a wrong picture, so `test_render.c` checks the bound
rather than assuming it. Both failure modes were confirmed to fail the test
before the implementation was restored.

### 5.2 Which sixteen bytes move, and why not the ones first proposed

The first proposal was the six playfield streams `$C3-$F8`, on the grounds that
54 bytes is generous. The census says that is the worst possible choice: the
**kernel** reads those six streams twice per scanline pair at exact cycle
positions, so relocating them puts a plane read in the tightest budget in the
game for no benefit beyond headroom.

What moved instead, chosen off the phase columns:

| block | bytes | read in | written |
|---|---|---|---|
| `$AC-$B4` | 9 | **vblank only** — never by the kernel | four EOR sites, only when a dot is eaten |
| `$BC-$C2` | 7 | **overscan only** | `LF5A0`'s swap, at a round end |

Sixteen bytes, neither on the kernel path, both written at frequencies measured
in events per second rather than per frame. With `$F9` that is 17 cells against
a need of 12-13, which clears the *"need plus two"* margin a port should
insist on: one that fits exactly has no room for the cell the next bug needs.

**The rule:** *choose what to evict by how often it is written and who reads
it, not by how big it is.*

---

## 6. Three things the ROM does that the plan did not expect

### 6.1 SELECT walks TWO quantities, so the whitelist must pin both

`$F162` advances `$94` bits 7,6 through `00 → 80 → C0 → 00` — the three game
variations — and in the same breath advances `$96 & $F8` through
`$58 → $88 → $B8 → $58`:

```
LF186: STA  $94
       LDX  #$1E / STX $86
       LDA  $96 / AND #$F8 / CMP #$B8
       BNE  LF198
       LDA  #$58 / BNE LF19B
LF198: CLC / ADC #$30
LF19B: STA  $96
```

So "mode 11" is `$94` bits 7,6 = `11` **and** `$96 & $F8 = $B8`, and a
whitelist that pins only `$94` leaves two consoles agreeing about the variation
while playing different levels. Both go in the checksum. Combat §4.21 is the
rule — *the checksum must cover every cell that selects behaviour* — and this
is the cell that is easy to miss because nothing about `$96` looks like a mode.

### 6.2 `$9F` carries the black-and-white switch, and must stay OUT

`$9F` is dual-purpose and the two purposes look nothing alike. Vblank writes a
colour mask derived from `SWCHB` bit 3:

```
LF0F5: LDA SWCHB / LDX #$07 / LDY #$07
       AND #$08 / BEQ LF104
       LDX #$F7 / LDY #$03
LF104: ... STX $9F          ; $07 in colour, $F7 in black-and-white
```

and the four turn points read it as a game-logic flag, `LDX $9F / BNE`. Both
values are non-zero, so **behaviour is identical** — but two consoles with
different B/W settings hold different bytes there for the whole frame.

Put `$9F` in the checksum and the rig reports a desync between two machines
that agree about everything. Video Olympics §3.15 in a new place: *a cell the
netcode fills is not state the netcode should check* — and its converse, a cell
the PLAYER's furniture fills is not state either. Black-and-white stays local,
like Dragster's.

### 6.3 The bank split has to be by phase, not by address

§3's branch-clean split at `$F5A0`/`$FC48` is necessary and **not sufficient**,
and this is the correction that matters most for the build. A bank switch is a
jump, so everything that runs between two switches must be in one bank —
including every subroutine the phase calls. Minimising *branches* across an
address boundary says nothing about that; 18 cross-bank `JSR`s would mean 18
switches a frame, not two.

The right measurement is the transitive footprint of each frame phase, code
plus every table it actually reads:

| phase | code | data | total |
|---|---|---|---|
| A — VSYNC + vblank band, `$F0E4-$F243` | 1952 | 194 | **2146** |
| B — kernel, `$F249-$F41F` | 471 | 264 | **735** |
| C — overscan band, `$F420-$F4E9` | 1281 | 152 | **1433** |
| D — cold, `$F0CA-$F0E3` | 315 | 128 | **443** |

with **A∩B = 0 and B∩C = 0** — the kernel shares nothing with either band, the
cleanest seam in the game. A alone is 2146, 98 bytes over a bank, and splits at
its one natural fissure (`$F228 JSR LF859`, the whole dot engine).

That gives four game banks, not two, and **four bank switches a frame**, each
placed where the stack is empty and the cost is absorbed: `$F228` inside the
vblank timer, `$F244` in front of `STA CXCLR / STA WSYNC`, `$F420` in front of
the `STA WSYNC` at `$F422`, `$F4EA` in front of `$F0E8`'s.

*Worth doing early in the next port:* compute each phase's transitive footprint
and the pairwise overlaps before choosing any boundary. The address-space
answer and the phase answer are different questions, and only the second one
builds.

---

## 7. M1: what a transaction costs, measured here

```
FRAMES 1177  ROUNDS 391  ERR $00
OPEN    n=1     mean=1.00 min=1 max=1
WRITE   n=392   mean=1.00 min=1 max=1
STATUS  n=392   mean=1.00 min=1 max=1
READ    n=391   mean=1.00 min=1 max=1
TICK 3.0 frames for WRITE+STATUS+READ = 20.0 Hz
```

One frame per transaction, three frames per lockstep tick, 20 Hz — the same
figure Combat and Video Olympics measured, and `min = max = 1` on every step,
so it is not a mean hiding jitter.

That is the number `DMK EQU 4` is chosen against: a 4-frame tick is 15 Hz
against a 20 Hz transport, so the transport has room and a tick that misses is
a stall rather than a permanent deficit. The family's rule is that this is
MEASURED and never inherited — the Intellivision ports believed a documented
30 Hz tick for years when it was 10 — and Dragster makes its `make echo` exit 1
rather than quote a sibling's constant. This one has now actually been run.

### 7.1 A harness and a ROM can disagree in silence, in both directions

The first run reported `ROUNDS 0` while the echo server, independently,
reported **588 rounds, 588 bytes, 51.00 ms mean inter-arrival**. Nothing was
wrong with either. `emu/latency.lua` arrived from a sibling carrying

```lua
local VOST, VOERR, VOFCNT = 0xF7, 0xD5, 0xFA
```

and a comment saying to keep those in step with the assembly by hand. This port
had moved the probe's counters off the top of RAM — a probe that puts its
counters under the stack is measuring how deep it nested — and the harness went
on tapping three cells that no longer meant anything.

Both halves of that are worth keeping. The harness reported a plausible,
quiet, *wrong* answer rather than an error; and the only reason it was caught
at all is that a second, independent observer — the echo server on the far end
of the socket — was counting the same thing a different way.

*The rule:* **a harness that taps a ROM by address must take the addresses FROM
the ROM.** `tools/mksyms.py` now reads them out of the assembler's listing and
writes the Lua table `emu/latency.lua` loads. And `DMSYMS` is passed as an
ABSOLUTE path, because MAME has to be run from its own tree or
`-autoboot_script` is silently ignored, so every relative path a harness opens
resolves against MAME's directory and not the project's.

*Also worth having two of:* the echo server's independent count is what turned
a silent zero into a diagnosis. A gate that measures one thing one way cannot
tell you it is measuring the wrong cell.

### 7.2 Observed, not caused by this port

`fujinet-pc` segfaults during its own shutdown — after `All devices shut down`,
in `NetworkProtocolTCP::dtor` — every time the rig sends it TERM. It happens
after the measurement is complete and does not affect the numbers, and it
reproduces with the stock distribution in `build/rig/fn1`, so it is recorded
here rather than worked around.

---

## 8. The structural port, and what each gate cost to make honest

M0 through M4a are done: the split build is byte-identical to the 1980
cartridge over 3000 frames, its frames are the same length as stock's, it
reads no console port, and both timed bands have room left.

```
make defs        53 equates agree with fuji_mailbox.h
make verify-org  byte-identical (4096 bytes); the split is the one descent finds
make zp          the census -- 121 cells used, 1 free, stack floor $FA
make phase       four game banks, computed from the frame phases
make anchors     74 declared sites, every one an instruction boundary
make banks       every bank fits; 5 seams, 2 of them fall-through
make probe       build/probe.bin -- 559 bytes, checkrom clean
make dodgem      build/dodgem.bin -- 16384 bytes, checkrom clean
make frames      900 frames, every one 262 lines, the same as stock
make inputs      every console-port read comes from the shim
make slack       neither band exhausted; worst frame leaves 10 ticks
make det         3000 frames byte-identical, 2840 distinct states
```

### 8.1 The measurements the netcode is built on

| | |
|---|---|
| transaction cost | 1 frame per step, **3 frames per round, 20.0 Hz** (§7) |
| frame | 262 lines, **4.27 bank switches per frame** |
| vblank band slack | mean 27.5 ticks, **worst 10**, never exhausted |
| overscan band slack | mean 30.6 ticks, **worst 10**, never exhausted |
| `DMGATE` | 8 ticks = 512 cycles of guaranteed headroom per step |

A tick is `DMK = 4` frames, so 15 Hz against a 20 Hz transport: the transport
has room, and a tick that misses is a stall rather than a permanent deficit.

### 8.2 Three gates that passed on nothing first

This is the section to read before writing the next one. Every one of these
looked like a working gate.

**`make inputs` passed with a patch deliberately removed.** Sixteen of the
twenty-four read sites are the four turn-decision points, each behind
`BIT $94 / BVC` — they execute only in the variation where a human drives the
chase car, and attract does not run it. Even STOCK reads two of its
twenty-four sites in attract. The gate now drives SELECT twice, RESET, and
both sticks, and **asserts the state it reached**: `$94` must show `$Cx` and
`$95` bit 7 must have been set. With that, the same removal produces a read
from outside the shim — twice in 1800 frames, which is also a fair measure of
how thin the coverage still is.

**`make frames` printed nothing at all.** The harness came from a sibling
ending in `add_machine_stop_notifier`, which never fires in this MAME. It
measured everything correctly and emitted no output, and a gate whose output
is empty cannot fail. `run_frames.sh` now treats a missing report as a failure.

**`emu/latency.lua` reported nought rounds while 588 completed** (§7.1) — the
cell addresses were hand-copied from a sibling and this port had moved them.
The echo server's independent count on the far end of the socket is what
turned a silent zero into a diagnosis.

*The rule the three share:* **a harness and the thing it measures can disagree
in silence, and the harness will report the quiet answer rather than an
error.** Drive the code you are judging, assert you reached it, take addresses
from the build, and treat no output as failure.

### 8.3 What `det` found that nothing static could

Four bugs, and three of them were the same mistake wearing different clothes:
a table-relative address written as a literal.

1. **The pointer HIGH bytes** — declared, and obvious once the tables moved.
2. **The pointer LOW bytes** — `LDA #$94` is a literal that says nothing about
   where the table is. Both halves are immediates and neither is wrong alone.
3. **The comparisons that TEST those pointers** — `CMP #$CA` is the digit
   table's end, `CMP #$8C` is where the crash animation's walk stops. The scan
   that finds these looks for `LDA <pointer cell>` followed by `CMP #imm`;
   every immediate in that shape is an address, not a number.
4. **A pointer built by 16-bit ARITHMETIC** across four instructions, which a
   sweep for `LDA #imm / STA zp` cannot see.

And one that was structural rather than arithmetic: **duplicated tables at
different addresses**. The digit pointers are built in G0 and dereferenced in
G2. `tools/check_pins.py` is the generalisation — every label in the pinned
span resolves to one address in every bank, checked in the symbol table before
linking, because `det` can only find that class by running long enough to
reach the event that follows the pointer. It took 291 frames to reach the
first car crash.

### 8.4 Where the two scanlines went

The split build measured 264 lines against stock's 262, on every frame.
`emu/seams.lua` records the scanline each bank switch lands on:

```
bank 1 at line   6.7     inside the vblank band      absorbed
bank 2 at line  14.6     inside the vblank band      absorbed
bank 3 at line 231.9     in front of $F424's WSYNC   absorbed
bank 0 at line 263.3     after the overscan spin     NOT absorbed
```

Two fixes. `DMMIX` ran from each bank's entry dispatcher, which is *before*
the band's timer is armed — so its cycles delayed the arm, delayed the spin,
and lengthened the frame. Moved inside the band, the spin swallows it. That
also needed `$F0F5`'s `SWCHB` read to go back to the live port, which is not a
concession: black-and-white is a local preference and is not on the wire.

The seam at 263.3 has no wait on its far side, so the overscan band is one
tick shorter and the switch fits in the room that makes. It costs 64 cycles of
slack in the band the netcode does not run in.

*The rule:* **work added before a timed band lengthens the frame; the same
work inside it is free.** Video Olympics §3.13 says it for work of varying
length; it is just as true of work that is always the same size.

---

## 9. The stall, and a gate that was measuring the attract screen

### 9.1 The primitive, proved before anything rests on it

A stall is a frame drawn normally with the game-logic chain skipped. Dodge 'Em
advances its simulation in two places, so there are two gates:

```
$F228  JSR LF859   the dot-and-scoring engine, in vblank -- folded into
                   DMTOG1, the bank switch that seam already needed
$F4C6  the movement chain, in overscan: LF5BF turns the cars, LF5A0 swaps
       the players' saved blocks, and $F4E0-$F4E9 step the frame counters
```

**The counters are inside the gate**, not outside it. Video Olympics §3.16 is
the rule: everything left ungated becomes a function of the local stall
pattern, and the stall pattern is the one thing two consoles differ in by
design, because absorbing it is what lockstep is *for*.

`DMADV` defaults to "advance" every frame and the gate clears it. That
direction is load-bearing: `DMADV` lives at `$C0`, which the cold clear sweeps
to zero along with the rest of the page, so a gate that only ever *cleared* it
would leave the console stalled from power-on — drawing a perfect still
picture of a game that never starts.

`make stall` builds the image twice, once with `DMSTALLT=1`, which stalls every
other tick with no network involved. It measures the mechanism rather than the
transport, and requires both halves:

```
the simulation advanced on 99.9% of frames normally, 69.2% when stalling
the picture: 261:1633 262:173 -- identical in both
```

### 9.2 `make frames` was measuring the attract screen

This is the third gate in this port to pass on the wrong workload, and it is
worth recording because it looked *more* convincing than the truth.

Measured in attract, Dodge 'Em runs a flat 262 lines and the gate asserted
"every frame the same length, and that length is stock's". Driven into a real
match it runs **261 and 262 mixed** — because the game itself varies, and
stock varies identically:

```
stock, driven:  LINES 261:1327 262:173
split, driven:  LINES 261:1327 262:173
```

So the flat 262 was a fact about the attract screen, and the assertion built on
it would have been satisfied by any build that also idled. The gate now
compares **the whole distribution** against stock's, which catches a frame the
netcode lengthened *and* one it shortened, without needing to know which
lengths the game is entitled to. Reverting the overscan timer patch shifts the
entire distribution up by one line and the gate says so.

*The rule, now three times over:* **drive the code you are judging, and assert
you reached it.** `make inputs` saw nine of twenty-four sites, `make frames`
measured an idle screen, `emu/latency.lua` tapped cells that had moved. Each
reported a clean, quiet, wrong answer.

---

## 10. The session, and four failures that all looked like silence

`make session` brings up one console, one `fujinet-pc` and a real relay, and
requires the relay to name the console:

```
127.0.0.1:51264 connected
127.0.0.1 is DODGEM (NTSC)
session: PASS
```

One console cannot pair — that takes two — so what this proves is the appkey
read, the fallback, the path buffer, the `N:` open and the handshake. It
separates "the socket works" from "two consoles agree", and the second is much
more expensive to debug.

Getting there cost four rounds, and every one of them presented as the same
thing: the relay log saying nothing at all.

### 10.1 The cold clear ate the session

The session spends a socket and a handshake filling the netcode's cells and
then hands the console to the game — at `$F0CA`, whose first act is
`LDX #$FF / TXS / INX / TXA / STA VSYNC,X / INX / BNE`, a sweep of `$00-$FF`
that clears the TIA and every byte of RAM. The harness reported
`ent=00 err=00 tick=00 nst=00`, which is exactly what a wiped netcode looks
like from the outside and is indistinguishable from one that never ran.

The answer is not to bound the game's clear — it is stock code and `det`
depends on it. It is to not run it on the path that has something to lose. The
boot bank does a **bounded** clear of its own (the TIA, and the game's cells,
and not the netcode's) and a networked handover enters G3 at a **second cold
entry past the sweep**. The un-networked path still goes through `$F0CA`
exactly as the cartridge does, which is what keeps `make det` meaningful.

### 10.2 A one-shot hotspot is not an arm-and-commit pair

`FH_PATHO` and `FH_PATHC` are in the bit-7-set half of the control page, which
is the ONE-SHOT half: the data comes from the store itself. The arm-then-commit
pair belongs to the registers below `$80`. Writing

```asm
        lda     #FP_SEL0
        sta     FNRSEL+FH_PATHO
        sta     FNCMT           ; <- wrong: commits whatever was armed last
```

is not a no-op with a wasted cycle. fujinet-pc logged `rs232_open()` and then
`ERROR: deviceSpec is empty`, and the relay never saw a connection.

### 10.3 "A = 0 on success" was true and useless

`CSAKGET` documents itself as returning zero on success, and on an appkey that
does not exist it returned zero anyway: fujinet-pc logs `fopen … err` and the
console sees a perfectly ordinary empty reply. The fallback to the build-time
endpoint never ran, and the devicespec stayed empty.

The fix is not a better convention. **The cartridge publishes the active path
buffer's length at `$1F17` and republishes it on every change**, so "is there a
devicespec" is a fact to be read rather than a return value to be trusted:

```asm
        jsr     CSAKGET
        lda     FNPLEN
        ora     FNPLEN+1
        bne     DMB2            ; something is in the buffer, whatever said so
        jsr     DMFALLB
```

### 10.4 The gate was grepping for the wrong evidence

With all three fixed, the console opened a socket, sent twelve bytes, and was
named — and `make session` still reported FAIL, because it grepped the relay
log for the word `HELLO`. The relay does not log the message name. It logs the
**result** of one: `is DODGEM (NTSC)`.

*The rule, and it is the same one as §8.2 from the other end:* **grep for the
evidence, not for the message.** A gate that looks for the name of a thing
rather than the trace it leaves will fail on a system that is working, and the
three real bugs above were found while chasing it.

### 10.5 What the harness reads

`emu/sess.lua` reads the netcode's own cells rather than the screen, with the
addresses generated from the assembler by `tools/mksyms.py` — for the reason
§7.1 gives. It also taps the path port directly, because
`pathchars=0 pathops=4 pathlen=0` is a diagnosis and "the relay saw nothing"
is not.

---

## 11. Two consoles, one match

```
match: PLAYER1 (host) vs PLAYER2, seed $5535, delay 2, variation 3
   0 CRC MISMATCH lines
  ok   the relay paired the two consoles
  ok   both consoles snapshotted the same tick
  ok   the two consoles agree byte for byte at the snapshot tick
  ok   the two consoles are on the SAME game variation
  ok   console 1 ran 793 ticks       ok   console 2 ran 805 ticks
  ok   no transport error ($00) on either

RIG PASS
```

This is the first gate that exercises the transport and the mixer at all.
Everything below it proves the un-networked path is untouched and that one
console reaches a relay; nothing below it has two machines agreeing about a
tick.

The verdict asserts more than agreement, because two machines that agree about
nothing agree perfectly (Combat §4.18). It requires both to have **reached**
the snapshot tick and to have run hundreds of them — and the run before it, the
one that failed, is the illustration: `the two consoles never disagreed` passed
while every other line said FAIL, because neither console had started.

### 11.1 Three harness bugs, and the third was mine twice over

The rig failed three times before it ran, and none of the failures was in the
ROM.

**The harness had the sibling's cell addresses**, and a rename had turned the
comment above them into a claim that they were Dodge 'Em's. Every one was
Tennis's. `tools/mksyms.py` generates them from the assembler now, as it does
for `latency.lua` and `sess.lua` — §7.1's rule, arrived at for the third time.

**`DMSYMS` was a relative path.** MAME must run from its own tree or
`-autoboot_script` is silently ignored, so it resolved against MAME's
directory. The Lua error killed the tap, which reads as a console that never
reached the snapshot, which reads as a desync.

**And the fix for that broke the script.** The comment explaining it went
*inside* a continued command:

```sh
    PLAY_INJECT="..." \
    # DMSYMS ABSOLUTE. ...        <- ends the continuation
    SECS="$SECS" ... \
```

A comment after a `\` ends the continuation, the environment assignments become
a command of their own, and the script exits without running either console.
Which also reads as a desync. The comment is above the loop now, and it says
so.

*The rule this port keeps re-deriving, now from a fourth direction:* **a
harness that fails silently is indistinguishable from the bug it was built to
find.** Three of this port's gates have passed on nothing, and three of its
harnesses have failed on something that worked. The defence is the same either
way: generate what can be generated, assert what was reached, and make silence
fatal.

---

## 12. The repair, and three injection targets that could not work

```
  ok   the relay saw the injected disagreement (73 line(s))
  ..   mismatches span ticks 62-69; the match ran 1352 ticks
  ok   the mismatches STOPPED, and the match ran on for 1283 more ticks
REPAIR PASS
```

This gate asserts the **opposite** of every other one. Console 1 is built to
corrupt its own checksum for eight ticks, so mismatches are the point and
silence would mean the injection missed — and what has to be true is that they
*stopped*.

`dmnet.inc` arms `DME_RSY` when a record's checksum for a tick this console has
also sampled disagrees with `DMCRCV`; `dmcap.inc` acts on it by clearing
`IW_RST` in this console's own wire byte. A synthetic RESET, ANDed with the
peer's and delivered through the delay ring, so **both machines act on it at
the same tick**. Dodge 'Em's own RESET path re-seeds every cell the simulation
has (`LFC41`, `LF032`, `LF506`), which is a better repair than anything
eight-byte records could push across.

### 12.1 Why the corruption is of the CHECKSUM and not of the state

Three attempts were made at corrupting the simulation first, and all three
failed the same way:

| cell | why it looked right | why it is not |
|---|---|---|
| `$98` | called the score, in `DMCRC` | its low bits are a DIGIT-POINTER WALK — `LFB7C` steps them down by six and resets at `$0B` |
| `$B5` | player A's saved block, in `DMCRC` | `LF09F` rewrites it from a ROM constant every round start |
| car positions | the obvious pick | driven from the stick and the track every tick (Video Olympics §3.18 says so) |

The pattern is not bad luck. **Every cell `DMCRC` covers is one the game
rewrites within a tick** — which is exactly why those cells are worth
checksumming, and exactly why a corruption in one is gone before the next
boundary samples it. The middle attempt is the instructive one: it produced a
visible six-tick divergence in the state dumps and **zero** CRC mismatches at
the relay, because the game had overwritten it before `DMCRC` ever ran over it.
A gate built on that would have reported a repair that never happened.

The one cell that would have held still is the per-row dot bitmap — nothing
writes it but the four dot-eating sites, and only when a dot is eaten. **It is
also the one this port evicted into a cartridge text plane**, which a debugger
cannot write, because the planes are cart-to-console. The same decision that
made this port possible is the one that ruled out the obvious injection.

So the corruption is applied to `DMCRCV` directly, which is both smaller and
more honest: what is under test is the netcode's response to a checksum that
does not match, not the game's ability to hold a corrupted byte.

### 12.2 Two harness bugs on the way

**`playdiff.py` compared a wrapping tick.** The tick on the wire is eight bits,
so keyed on it directly, ticks 600 and 88 and 344 are the same key and every
lap overwrites the last. A comparison that should have spanned nine hundred
ticks silently spanned the final 256, and reported "0 differ" on a pair that
had demonstrably diverged. It reconstructs the lap now — Combat §4.19 says the
relay has to do the same, and for the same reason.

**The verdict raced the relay's own logging.** It compared the last mismatch's
position in the file against the file's length; the verdict runs when the
consoles exit and the relay is still writing, so the last mismatch *was* the
last line and the gate reported "nothing repaired" on a run that had recovered
forty seconds earlier. It measures in TICKS now, which do not move once
written.

---

## 13. The session blocks the frame loop, and what that costs

The boot bank's session is **blocking**: `FNGO` waits out each transaction, and
while it waits the console is not drawing a frame. With no relay listening,
`make frames` measured

```
stock:  LINES 261:1327 262:173
split:  LINES 261:1102 262:30 358:3 420:7 421:358
```

— 358 frames of 421 lines, about six seconds of a rolling picture while the
console read an appkey, opened a socket and waited to be paired.

Two things were done and only one of them is a fix.

**The wait is bounded.** `DMSTPOLL` is 64, about a second: pairing is instant
once the second console connects, so a longer budget only helps a console
waiting for an opponent who is not coming — and that is the case that should be
paced, not extended.

**`make frames` skips the boot.** The boot bank does not run the game's frame
loop at all, so measuring it there would be measuring the handshake rather than
the port; the sibling harness carries the same allowance. It is a SKIP with a
stated bound rather than a filter on odd frames, and **everything after it is
required to match stock exactly**.

That second change immediately made the gate weaker in a way worth recording.
The drive schedule was absolute, so with the boot skipped every switch press
landed inside the skip: the distribution collapsed from `261:1327 262:173` to a
flat `261:1500` and the gate went on passing, having quietly stopped exercising
RESET, SELECT and both sticks. **A gate that measures a tamer workload than it
did yesterday is a gate that got weaker without saying so.** The schedule is
relative to the skip now.

### 13.1 The real fix, not done

**Done, in §16.** The bound described above was never the bound the code
enforced, which is the first thing §16 is about.

Pace the session against the boot bank's own display kernel — one poll per
drawn frame — so a player can wait for an opponent for as long as they like
with a stable picture and something on screen saying so. `src/dmdisp.inc` is in
the tree for exactly that and is not wired up: the boot bank draws no text yet,
and the screen is a colour rather than a word.

That is the largest single piece of remaining work, and it is cosmetic in the
sense that nothing about the match depends on it — and not cosmetic at all in
the sense that a player with no opponent currently sees six seconds of rolling
picture and then a game that started without telling them.

## 14. Nineteen green gates and a picture that shifted

The port passed every gate in the ladder, the relay counted 4897 records with
zero checksum mismatches, and the first person to run `make play` and look at
the screen said the display was shifting every other frame on both consoles.

It was every *fourth* frame — `DMK` is 4 — and it was 97 scanlines:

```
in a match:   LINES 261:675 358:224 421:1      one frame in four, both consoles
stock:        LINES 261:1327 262:173
```

### 14.1 Why nineteen gates had nothing to say

`make frames` is the gate for exactly this claim: *every frame the length stock
measures*. It runs **one console with no relay**. The session fails to pair,
falls back, `DME_NET` stays clear — and `DMWAIT`'s second instruction is

```asm
        lda     DMENT
        and     #DME_NET
        beq     DMWAIT9         ; no match: nothing to step
```

So the gate that exists to prove the netcode does not move the raster was
measuring a build in which the netcode never ran. Every other frame-shaped gate
had the same hole: `det`, `stall`, `slack` and `inputs` are all single-console.
The rig is the only harness that pairs two consoles, and the rig measures
agreement — and two consoles that agree perfectly can both be drawing 358-line
frames.

**This is the same failure as §9.2 and §8.2, in its most expensive form.** Not a
gate that passed on nothing, but a gate that passed on a *different build*: the
un-networked one. The netcode's per-frame cost had never been measured at all.

`make rig-frames` is the fix — `emu/frames.lua` under the rig, both consoles,
in a real match, with the relay required to have paired so it cannot pass on
two consoles playing alone.

### 14.2 What the trace said, after four wrong theories

Everything inferred from `INTIM` alone was wrong. The reads came back as 113
where the only two arms in the whole build are `$28` and `$23`, and four
successive theories about prescalers and wraps were all refuted by the next
measurement. `emu/ftrace.lua` stops inferring and records the frame as a
sequence — bank switches, timer arms, blits, transport dispatches, every
`INTIM` the CPU is handed — each stamped in scanlines from the previous VSYNC.
Two frames, side by side:

```
262: 6:T28 12:B2 12:i32 13:s ... 32:i8 32:s 33:i7x59  232:B3 233:T23
358: 5:T28 6:CAP{ 14:}CRC 19:PF5 PF7 PF8 PFA (x9) 40:B2 40:i113 41:s ... 129:i7x58 328:B3
```

Read across, the healthy frame switches to the kernel bank at line 12 with
`INTIM` at 32 — real slack — spends 10 steps and starts the picture at line 33.
The long frame reaches the same switch at line **40**, by which time the vblank
band armed at line 5 (`$28` = 2560 cycles ≈ 34 lines) has **already expired**,
and `INTIM` reads 113 because the RIOT keeps counting after it underflows.

Two independent faults, and the arithmetic closes: **28 lines** of vblank work
that did not fit the band, and **68 lines** of `DMWAIT` spending 113 counts of
slack that did not exist. 262 + 28 + 68 = 358.

### 14.3 Fault one: a gate that only works while the timer is running

```asm
DMWLOOP lda     INTIM
        cmp     #DMGATE
        bcc     DMWAIT9
```

The comment above it claimed the loop *cannot overrun by construction*. It
cannot, while the timer is counting **down**. After an underflow the RIOT keeps
going and `INTIM` reads large again — and a large `INTIM` is precisely what
this loop was written to treat as room. It spent all 113 imaginary counts on 43
transport steps.

The transport was being driven entirely by that accident. It is why the match
worked: 43 steps on the tick frame and none on the others.

The fix tests the band's **expiry** before its **value**, and the order is not a
preference — reading `INTIM` clears the underflow flag, so a test after the read
tests a flag the read has just destroyed:

```asm
        bit     TIMINT          ; already underflowed? then there is no band
        bmi     DMWAIT9         ;   left, whatever INTIM claims
```

### 14.4 Fault two: a cost comment that was never measured

`src/dmpoke.inc` justified the eviction like this:

> the dot bitmap is written when a dot is actually eaten, and player B's saved
> state at a round end. **Neither is a per-frame cost.**

`emu/pokes.lua` counts blits against frame length, and the claim is false:

```
  276 x  261 lines, 9 blits, ----
   93 x  358 lines, 9 blits, TICK
   23 x  262 lines, 0 blits, ----
    7 x  262 lines, 0 blits, TICK      <- a tick frame that fits, and is fine
```

**370 frames in 400 fire nine blits.** `LF032`, the track setup, seeds all nine
dot rows to `$FF` inside the same loop that lays down the six playfield streams,
and it runs on very nearly every frame. Nine blits is about 900 cycles where
nine `sta $AC,x` were 45, and `make slack` says the vblank band's worst frame
leaves 576. The netcode's tick-boundary work — capture plus checksum, about 600
cycles — had nowhere to fit.

The fourth line of that table is the one that proves it: a tick frame with no
blits is 262 lines and perfectly healthy. It is the *combination* that
overruns.

The seed writes a value the plane usually already holds — `$FF` over a row of
dots nobody has eaten — so each poke site now compares first:

```asm
DMPOKED cmp     DMDOTS,x        ; unchanged? then there is nothing to write
        beq     DMPOKE9
```

Four cycles to find out against a hundred to do it anyway. The plane is the
authoritative storage, so writing the byte it already contains cannot be
observed by anything: a cost removed, not a semantic changed.

### 14.5 After

```
in a match:   LINES 261:900      both consoles, 0 frames off the mode
relay:        0 CRC MISMATCH
```

**The lesson is narrower and sharper than "test more".** Every gate in this
ladder was written to measure the port. Nineteen of them measured a build in
which the feature under test was switched off, and none of them could say so,
because a console with no opponent is a *valid* configuration that they were
all quietly falling back to. A gate that can silently measure the fallback path
is a gate that will eventually measure only the fallback path.

The rig existed and was the only harness that could have caught this — it was
pointed at agreement, and never at the picture.

## 15. The port had never run a match

`make play` put two windows on a desk and a person looked at them. One console
flashed between colour and black-and-white; neither RESET nor SELECT did
anything on either. Every gate in the ladder was green, the relay had counted
4897 records with zero checksum mismatches, and `playdiff` said the two
simulations agreed on every tick it compared.

They agreed because **both consoles were frozen**. The game had been held in
permanent RESET since the instant either of them joined a match, and two frozen
consoles agree perfectly.

Behind that one bug were four more, each of which the freeze had been hiding.

### 15.1 The wire byte is not a port byte

`DMCAP` packs SELECT at bit 5 and RESET at bit 4, because bits 0-3 are the
stick. `SWCHB` puts RESET at bit 0 and SELECT at bit 1. `DMNETSW` stored them
straight across:

```asm
        and     #IW_SEL|IW_RST  ; bits 5 and 4...
        sta     DMSWB           ; ...into a byte the game reads at 1 and 0
```

Both port bits therefore read zero for ever — **and they are active low**. The
game saw RESET and SELECT held down from the first frame of every match. It
re-ran its track setup on very nearly every frame, which is where §14.4's nine
blits came from, and no press by either player could reach it, because the bits
they would have cleared were already clear.

Tennis's `tncap.inc` carries this bug's mirror image and its epitaph: *"both
halves look right in isolation and the pair is silently broken. It survives
every gate that only checks agreement: two consoles that both ignore SELECT
agree perfectly."*

The same block had a second fault. `SWCHB` bit 6 is P0's difficulty and bit 7 is
P1's; the host drives the left port and IS P0, the guest is P1 — but `DMLOC2`
is whichever of the two *this* console is, and the derivation was role-blind.
Two MAMEs with identical switch defaults never differ, so it could not show.

### 15.2 A tick that ran partly

The sim advances once per FRAME; the inputs are fixed once per TICK, and a tick
is `DMK` = 4 frames. So the quantity that must be identical on both consoles is
the number of ADVANCED frames. `DMADV` was set every frame and cleared whenever
the peer's byte was missing — so a record landing part way through a tick
stalled the frames before it and advanced the frames after it, and that tick got
fewer logic steps here than it got there.

```
console 1:  advanced=1171  stalled=29      both on tick 43
console 2:  advanced=1183  stalled=17
```

Nothing brings two consoles back from that. The decision is taken once now, at
the boundary, and on a stall **the phase is not stepped** — the next frame is
the same boundary again, which is what retrying a tick means. Tennis states the
rule in one line and this port had to measure it: *"the frame counters are not
ticked either, which is what keeps $84 a count of simulated frames on both
consoles however differently they stalled."*

Afterwards: `advanced=1182 stalled=18 tick=38 $82=$AB` on both.

### 15.3 The one unsigned compare

```asm
        lda     DMRWAT
        sec
        sbc     DMTICK
        bcc     DMREM9          ; behind us: nothing to apply
```

Wrong in exactly one place — and the seed parks the console there. `DMTICK`
starts at `$FF`, the peer's first record is stamped its `$FF + DMD` = `$01`,
and `$01 - $FF` is 2 **with a borrow**: the carry says "behind us" about a peer
two ticks ahead. Every match began with the sim frozen across the wrap for a
number of frames that depended on when each console's first record happened to
land — a different number on the two consoles.

The receive path at `DMCO3` had always done this test signed. This one had not.

### 15.4 Three countdowns outside the gate

`DMOVGATE` was patched in at `$F4C6`, which gates the movement chain: `LF5BF`'s
turns, `LF5A0`'s swap, and the `$82`/`$97` counters. The three delay countdowns
at `$F42E`-`$F452` sit **before** it:

```asm
        JSR     LF577
        LDA     $86 / AND #$3F / BEQ / DEC $86      <- ran on stalled frames
        LDA     $94 / AND #$3F / BEQ / DEC $94      <- and this
```

Video Olympics' §3.16 is the rule: everything left ungated becomes a function of
the local stall pattern, and the stall pattern is the one thing two consoles
differ in by design. The gate moved to `$F42E`, the first instruction after
`LF577`, where one test covers the countdowns, the movement chain and the
counters together.

### 15.5 The handover, and a zero that means "everything pressed"

Two consoles hand over to the game bank whenever their own session finishes, and
the poll in between runs for however long the other player takes to arrive. The
game bank is entered past `$F0CA`'s sweep precisely so the netcode's cells
survive it — so whatever the boot bank left in the *game's* cells went into the
match, and it was not the same on both. They disagreed from their very first
tick, on `$86`, by one.

The bounded clear now runs a second time, at the handover, after the seeding —
safe because the ranges are disjoint by construction.

And it leaves the four input shadows at `$FF` rather than at zero, which is the
clear's one sharp edge: between `DMZERO` and the first derivation a frame can be
drawn in which the game reads `DMSWB` as `$00`, and a zero `SWCHB` is RESET and
SELECT held down with the stick shoved in every direction at once (Combat
§4.8). It showed as exactly one idle frame in a hundred and eight, on one
console.

### 15.6 Why nothing caught any of it

Every one of these is invisible to a gate that compares the two consoles to each
other, and that is what the rig did. Worse, three of them are invisible in
ATTRACT specifically, because with nobody's hands on anything every byte on the
wire is `IDLE` — and a stale `IDLE` and a fresh one are the same byte. The
netcode's own `dmnet.inc` says exactly that about a different bug, one section
earlier.

Two gates now assert values rather than agreement:

- **`make rig-switch`** — the synthetic `SWCHB` is a faithful port byte: RESET
  and SELECT read high at idle and reach the game when pressed. It is the gate
  that would have caught 15.1 on the day it was written.
- **`make rig-frames`** (§14) — the raster, in a real match.

And three harness bugs on the way, all of the same family as the ones they were
hunting:

1. `switch.lua` sampled `DMSWB` from a frame notifier. `$87` is band-local — the
   kernel writes it as glyph scratch about twelve times a frame — so the gate
   reported values the shim cannot produce and **failed a correct build**. It
   samples on the VSYNC write now, the last point the shim wrote it.
2. It then failed on 13 idle frames in 180, which was exactly the delay it
   exists downstream of: a press lands `DMD` ticks later and leaves the same
   way. Every window has a settling margin now.
3. Its first verdict printed *"ok SELECT reached the game in 60 of 60 held
   frames"* about a build in which bit 1 was stuck at zero. **A bit that is
   already low cannot be evidence of a press.** The press check is only made
   where the idle baseline was clean.

`check_zp` also did its job: moving the difficulty pair into a zero-page cell
spent the one spare the census insists on holding back, and it failed the build
rather than let the map fit exactly. The pair lives in the cartridge text plane
now — it is two console switches, so it changes never, and the poke fires only
on a change.

### 15.7 After

```
playdiff: 659 ticks compared, 0 differ -- the two simulations never diverged
relay:    0 CRC MISMATCH
SWCHB:    idle $0B  select $09  reset $0A     identical on both consoles
```

**The lesson is the one the family keeps relearning, in its sharpest form yet.**
Nineteen gates were green over a port that had never once run a match. Not one
of them was wrong about what it measured; they measured agreement, and two
consoles that are both broken in the same way agree perfectly. The only
instrument that found it was a person looking at a screen.

## 16. The wait that was not bounded, and the real cart it would have failed on

Combat's first real cartridge came up `NO NETWORK / LOCAL PLAY`: a path no rig
had ever run (no username appkey) sent a HELLO with no name. This port does not
read a username at all, so that bug cannot happen here. Looking for its
*class* — a path that only a real cartridge takes — found three things.

### 16.1 Sixty-four polls, counted in the register FNGO spins on

```
DMSTW:  jsr DMNSTAT      ; -> FNBEG, FNPB, FNGO
        ...
        iny              ; DMSTPOLL polls, then give up
        bne DMSTW
```

`FNGO` waits for ACKSEQ in an X-inside-Y loop that starts with `ldy #0`. MAME's
cartridge model answers **inside the commit**, so `FNGO` saw the answer on its
first look and came back with Y=0 every time. `iny` made it 1, and the loop
never ended. The bounded, one-second wait of §13 was in fact unbounded in
emulation. A rig with the second console twenty seconds late passed, after
74,940 STATUS polls.

A real cartridge forwards each transaction to its ESP32 and answers some
milliseconds later. `FNGO`'s inner sweep is about 3 ms. A reply between ~3 and
~6 ms comes back with Y=$FF, `iny` makes it zero, and the console **gives up
after one poll**. It then plays alone with its socket still open. To the relay
that is a console waiting for an opponent, so the next arrival is paired with
it and stalls on inputs that will never come.

`emu/rig.lua` now takes `CARTLAG_US`, which hides each new ACKSEQ for that many
microseconds of *emulated* time. `make rig-late` is console 2 arriving twenty
seconds late with a 4 ms lag. On the old code:

```
16:47:06 match: PLAYER1 (host) vs PLAYER2 ...    crc_ok 0
  FAIL console 1 ran 0 ticks                      (ent=$C0: playing alone)
```

### 16.2 The fix is Combat's

- **No budget.** The console waits for as long as an opponent takes, drawing
  `WAITING FOR / AN OPPONENT`. Each STATUS poll draws at least one frame.
- **`DMBGO`**, Combat's `CSGO`: the tail's `FNGO` launch, with the wait paced by
  `CDFRAME` and counted in RAM (`CSDLY`, `FNCNT`), never in X or Y. Every
  session transaction goes through it, including the appkey reads.
- **`dmdisp.inc` is wired up**, with three changes. Overscan runs off the RIOT
  timer, so the code between two frames is absorbed instead of added. Only the
  top sixteen rows are drawn or blanked, because rows 16–20 of plane 5 are
  the evicted game state (an assembly-time `ERROR` holds that). And the line
  count is stock's: `make session-wait` measures 261 on all 900 waiting frames.
- **CLOSE before giving up**, whenever the socket opened. Then `NO NETWORK /
  LOCAL PLAY` for a second and a half. With no cartridge at all, the console
  goes straight to the plain game as before, so `make det` still compares that
  path with the 1980 ROM.
- **The whole evicted block is seeded at boot**: DMDOTS, DMSAVB and DMDIFF. On a
  cartridge booted from the Lobby or CONFIG, plane 5 holds their last screen,
  which differs between the two consoles. MAME loads the ROM cold and never
  shows it.

### 16.3 The Lobby's path had never run

The Lobby writes the room's URL to appkey 27 as a bare `TCP://host:port/`, and
the console OPENs it as it stands, with no `N:`. Firmware master accepts a
devicespec that names its own scheme, but no rig had ever booted through the
key. `make rig-lobbykey` writes it exactly as the Lobby does and builds with a
dead fallback endpoint, so a pass can only have come through the key. It passed
first time.

The opposite of Combat's endpoint trap holds here: `DMFALLB` streams `UENDPT`
raw, so a hand-set `ENDPOINT` **must** carry the `N:`. Combat's adds it itself.

### 16.4 Four harnesses that assumed the boot was instant

The old boot drew no frames at all, so a single-console harness could treat
"power-on" as "the game started". A boot that draws a second and a half of
NO NETWORK broke that assumption in two ways, and neither was a ROM bug.

- **`inputs`, `stall` and `slack` scheduled SELECT at machine frame 60.** That
  is now inside the boot screens, the press never reached the game, and
  `inputs` failed honestly ("$94 never reached the two-player variation").
  The schedule now starts at the first switch to a bank that is not the boot
  bank's. FN_HOT_BANK is the marker; `BANKBOOT` comes from the build.
- **`det` ignored the cold clear by waiting one machine frame.** The clear
  now runs at the handover, seconds in, so its CXCLR strobes were sampled as
  frames stock never had. Stock's first sample has always been its *second*
  game frame, because the clear and the whole first frame fit inside MAME's
  first machine frame. The split now settles on its second VSYNC after the
  handover, which is the same frame of the same game: 3000 frames
  byte-identical, 2840 distinct states.
- `run_det.sh`'s failure path ran `diff | head` under `pipefail`, and died of
  SIGPIPE (exit 141) before it could print FAIL or say where.

The stalled build's line histogram gained one 285-line frame. That is the
handover from a drawn boot screen into the cold start, which the old boot,
having drawn nothing, could not produce.

### 16.5 After

```
rig-late       PASS   20 s apart, 4 ms replies, 0 CRC MISMATCH, ~850 ticks each
rig-lobbykey   PASS   paired through appkey 27 alone
session-wait   PASS   LINES 261:900
```


## 17. The first real match: the attract demo, on a rhythm

A real 2600 with a cart against the FujiNet Go 2600 desktop, both on the same
LAN, through fujinet.online. The relay paired them and the match ran for 65
seconds. Neither stick steered anything, and the cars paused on a regular
rhythm. The relay's tick 113 arrived about eleven seconds in: roughly 10 ticks
a second, against 15.

### 17.1 The match never started

The networked handover enters the game bank's cold path, and stock's cold path
leaves Dodge 'Em in its **attract demo**. The cars drive themselves there, and
no stick does anything. Stock wants SELECT twice and then RESET before both
players have a car. Nothing in a match did that:

- `DMMODE` and `DMLEVEL`, the whitelist, were defined in dmdefs.inc and used
  nowhere.
- `src/dmstart.inc`, which looked like it set up a networked start, is a
  sibling's cold path that is built into nothing.

A `rig-play` dump of the shipped ROM: `$95` bit 7, the attract flag, was set on
both consoles from the first tick to the last. The lane cells `$9E`/`$A5` never
changed. `$94` never left mode 00. The harness meant to press RESET at ticks
30–40, but it counted ticks from whatever was in RAM at boot, and the window
never came round. Every gate compared the two consoles with each other, and two
consoles both running the demo agree perfectly.

**The match starts itself now:**
- The handover arms `DME_RSY` on both consoles.
- `DMCAP` holds that press until `$86`, stock's switch debounce (30 frames after
  the cold path), has run out. Otherwise the press would land on a game that is
  ignoring the switches.
- The wire ANDs the two RESETs, so both consoles start on the same tick.
- At the head of the vblank band, `DMMIXV` pins `$94` to `$C0` and `$96` to
  `$B8` whenever that ANDed RESET is down: a human's RESET, a repair's, or the
  start. Stock's RESET handler then starts the game on variation 3.

**`make rig-steer`** asserts values, not agreement. It runs three matches in
which nobody touches a switch: the host's stick only, the guest's only, and
nobody's. Each must start itself on variation 3. Each stick alone must change
lanes (18–21 changes in about 1150 ticks), and with no hand on a stick no lane
may change.

### 17.2 The rhythm

Lockstep runs at about *delay ÷ one-way path* (Ballblazer's rule). The delay
was DMD × DMK = 8 frames.

`make rig-wan` is the first rig with a path in it:
- netem puts 20 ± 3 ms each way on the relay's port. That is the 41 ms round
  trip measured from here to fujinet.online, in a namespace of the rig's own
  (`unshare -rn`, so no sudo).
- `CARTLAG_US` hides each new ACKSEQ for that many microseconds of emulated
  time. MAME answers inside the commit; a cartridge answers after its trip to
  the ESP32.

The shipped ROM ran at **68%**, matching the real match. Taking the causes in
turn:

| change | speed |
|---|---|
| shipped | 68% |
| fujinet-pc with Nagle off (fw #2568) | 76% |
| the transport stepped in overscan too | 89% |
| a tick of 8 frames, not 4 | **100%** |

- **Nagle.** Firmware #2568 turned TCP_NODELAY on for N: TCP. The rig's
  fujinet-pc predates it, and so does the firmware the Go 2600 desktop embeds
  (33299489). With Nagle on, each small WRITE waits for the last one's ACK, a
  whole round trip. Real carts have had the fix since #2568. `rig-wan` now uses
  a fujinet-pc built with it (`WAN_FNPC`), and the desktop is re-pinned.
- **Once a frame.** A cartridge's reply comes back after the band it was asked
  in, so each WRITE, STATUS and READ costs a frame. The machine now also steps
  at the end of the overscan band:
  - G3's spin at `$F4EA` jumps to a second G2 entry, `DMOVSPIN`. It runs the
    same `DMWAIT`, then stock's spin, then the same switch to G0.
  - G2's dispatcher now dispatches before it steps, because `DMWAIT` spends Y,
    the entry index.
- **Duplicate WRITEs.** An empty STATUS no longer re-sends a record already
  sent. `DMRDN` holds the stamped tick from the WRITE to that STATUS, and is
  dead there otherwise. This made no measurable difference alone, but it keeps
  STATUS polling when there is nothing new to say.
- **The budget.** At 8 ms of reply lag the path was still about 9 frames
  against a budget of 8. `DMK` is 8 now: the phase takes three of DMENT's bits
  (`$E0`), and bit 5 was `DME_WARM`, which only the dead `dmstart.inc` read.
  The delay is 16 frames, about 267 ms, and the stick is sampled every 8 frames.
  - At 4 frames a tick, `rig-wan` ran 87–96% depending on reply lag.
  - At 8 it ran 98–100%, and `rig-wan` is 100.4% on both consoles from the
    32nd tick with no stalled frame.
  - `DMTICKF=4 ./build.sh` still builds the 4-frame ROM.

### 17.3 The harness

- `play.lua` reports `RATE`: tick boundaries against frames, from the match's
  32nd tick to a fixed tick. The rig starts and stops the consoles a second
  apart, and whichever is still running at the end waits on a peer that has
  gone.
- It also reports `STALLS`: every stalled frame by how far the peer's newest
  record was ahead. That retired a theory: no stall ever had the peer 4 ticks
  ahead.
- `play.lua` grew `PLAY_STICKS` and `PLAY_NOSWITCH`, and takes `CARTLAG_US` as
  `rig.lua` does.
- The harnesses read the phase mask, the phase step and `DMK` from the build
  (`dmsyms.lua`) rather than `$C0`/`$40`/4.
- **`rig-switch` failed a correct build twice on the way.**
  - First, the match's own start press landed in its first idle window.
  - Then its schedule was in video frames from each console's own anchor. The
    two consoles reach a tick at different frames, and the press both of them
    see is the AND of the two. At 8 frames a tick, SELECT stayed down for five
    ticks into the next idle window, until the later console let go.
  - Anchoring on the attract flag made it worse. The cold path clears `$95`
    before it sets it, and the two consoles caught that at tick 255 and tick 5.
  - The schedule now runs on the match's own tick, which both consoles count
    identically, and starts at tick 16, after the start press.
