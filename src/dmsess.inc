; dmsess.inc -- the boot bank: the socket, the handshake, and the fallback.
;
; Everything that happens ONCE, before a match, and nothing that happens during
; one. It is the only bank that may use the session half of the zero-page union
; -- FNDEV, FNCMD, FNNPR, FNTMO and FNCNT share addresses with the lockstep
; windows, and the two are never live together because this bank finishes
; before the game bank starts.
;
; EVERY FAILURE IS SOFT AND LANDS IN THE SAME PLACE. No cartridge, no SD card,
; no Lobby key, no relay, no opponent: all of them fall through to DMSLOC,
; which hands the console to the game un-networked. Combat's PORTING.md 4.13 is
; the rule -- a cartridge with no server is still a Dodge 'Em cartridge -- and
; `make det` depends on it, because the path it proves byte-identical to the
; 1980 ROM is the one every failure here arrives at.
;
; The reason is kept in DMERR's low nibble so a screen can say which it was
; without the code having to branch differently for each.

STARTLEN EQU    15              ; len + type + 13 bytes of START payload

; NO POLL BUDGET. The console waits for an opponent for as long as one takes,
; drawing WAITING FOR / AN OPPONENT a frame at a time, as Combat does. Two
; people picking the room from the Lobby arrive seconds or minutes apart.
;
; The budget this replaces was 64 polls counted in Y -- and FNGO spins on Y.
; MAME's cart answers inside the commit, so FNGO came back with Y=0 and the
; wait never ended; a real cart answering in ~3-6 ms came back with Y=$FF and
; the console gave up after ONE poll, played alone, and left its socket open
; for the relay to pair the next arrival with. `make rig-late` is that case:
; PORTING.md 16.

; Frames per FNTMO quantum, the same ~0.57 s the tail's spin loop measures out.
DMQUANT EQU     34

; The screens. SAY renders a string into a text row: two stores and a call.
SAY     MACRO   row,str
        lda     #(str)&$FF
        sta     CDPTR
        lda     #(str)>>8
        sta     CDPTR+1
        lda     #row
        jsr     CDSAY
        ENDM

; ---------------------------------------------------------------------------
; DMBENT -- the boot bank's entry. DMCOLD in the tail arms the cartridge and
; jumps here.
; ---------------------------------------------------------------------------
DMBENT:
; A BOUNDED CLEAR, and then an entry past the game's own.
;
; $F0CA sweeps $00-$FF -- the TIA and every byte of RAM. That is right for a
; cold start and fatal after a session: it wipes the very cells the socket and
; the handshake were spent filling. So this clears what the game needs cleared
; and nothing else, and a networked handover enters G3 PAST the sweep.
;
; Counting DOWN from $7F. Counting up from $00 to $FF would be the stock
; sweep's shape and would take the netcode's cells with it; counting down from
; the top of the TIA stops exactly where it should.
        jsr     DMZERO

        jsr     FNARM
        jsr     FNCHK           ; Z set if 'F','N' is there
        beq     DMB1
        lda     #FNENOC
        jmp     DMSLOCE         ; no cartridge at all: no screen, the plain game

DMB1:
; A cartridge is answering, so there is a screen to draw from here on. Only
; then: a console with no FujiNet behind it goes straight to the game exactly
; as it always did, and `make det` compares that path against the 1980 ROM.
        jsr     CDINIT
        jsr     CDBLANK
        SAY     1,STTITL
        SAY     3,STNET
        SAY     8,STCONN
        jsr     CDFRAME

; The room's URL, out of appkey 27 and into path buffer 0. It never touches
; console RAM: a URL is sixty-four bytes against the seventeen this netcode
; owns, so it goes from the reply window straight into the cartridge's own
; buffer and is emitted from there when the OPEN is built.
        lda     #DMAPPKEY
        ldx     #FP_SEL0
        jsr     CSAKGET

; ASK THE CARTRIDGE, NOT THE ROUTINE.
;
; CSAKGET's contract is "A = 0 on success", and on a key that does not exist it
; came back zero anyway -- fujinet-pc logs `fopen ... err` and the console saw
; a perfectly ordinary empty reply. Rather than depend on a convention that is
; already once wrong, test the thing that actually matters: the cartridge
; publishes the active buffer's length at $1F17 and republishes it on every
; change, so an empty buffer is a fact rather than an inference.
        lda     FNPLEN
        ora     FNPLEN+1
        bne     DMB2

; NO KEY IS NOT A FAILURE. A console with no SD card, a Lobby that has never
; written the room, a fresh tree with nothing published: all of them should
; still reach a relay, because a cartridge that refused to play because it
; could not read a PREFERENCE would be a worse cartridge. So fall back to the
; endpoint baked in at build time -- which is also what makes `make session`
; testable at all, since a lone relay on localhost has no Lobby behind it.
        jsr     DMFALLB

DMB2:
        jsr     DMOPEN
        bcc     DMSLOCF         ; nothing opened, so nothing to close
        jsr     DMHELLO
        bcc     DMSLOCC
        SAY     8,STWAIT
        SAY     10,STOPP
        jsr     DMSTART
        bcc     DMSLOCC

; ---- paired. Seed the lockstep and hand over ----
;
; SEEDED WITH IDLE, NEVER WITH ZERO. The wire keeps the hardware's active-low
; sense, so a zero byte reads as every console switch pressed and the stick
; shoved in all four directions at once (Combat 4.8). The first frames of a
; match run on these bytes.
        lda     #IW_IDLE
        sta     DMLOC0
        sta     DMLOC1
        sta     DMLOC2
        sta     DMRIN0
        sta     DMRIN1
        sta     DMRIN2
; The tick starts BELOW zero and the watermark below that, so the first real
; record is unambiguously newer than the seed and the first comparison in
; DMREMOTE is a stall rather than an accidental match.
        lda     #$FF
        sta     DMTICK
        lda     #$FE
        sta     DMRWAT
        lda     #NS_WISS
        sta     DMNST

; DMENT BEFORE DMRDN, because DMROLE *IS* DMRDN.
;
; The union is documented three files away and the seeding block zeroed the
; record cursor first, which threw the role away before reading it -- so the
; guest came up as a host, both consoles put their own stick in the high
; nibble, and every checksum agreed because the error was symmetric.
;
; The lesson is not "be careful with unions". It is that a union whose two
; halves are named differently reads as two cells, and this ordering is the
; only thing keeping it honest.
        lda     DMROLE
        and     #1
        asl                     ; 0 -> $00 host, 1 -> $02 guest
; DME_RSY ARMED FROM THE FIRST TICK, ON BOTH CONSOLES: the match STARTS. The
; game bank's cold path leaves Dodge 'Em in its attract demo, where the cars
; drive themselves and no stick does anything, and stock wants SELECT twice and
; RESET before both players have a car. DMCAP presses RESET on the wire as soon
; as the game will take it, and the mixer pins variation 3 when it lands. The
; first real match came up in attract on both machines and nobody could steer
; (PORTING.md 17).
        ora     #DME_NET|DME_RSY
        sta     DMENT

        lda     #0
        sta     DMERR
        sta     DMRDN
        jmp     DMHAND

; ---- every failure arrives here ----
;
; CLOSE FIRST, IF ANYTHING IS OPEN. A console that gives up and plays alone
; with its socket still up is, to the relay, a console waiting for an opponent:
; it pairs the next arrival with it, and that player's match stalls on inputs
; that will never come.
DMSLOCC:
        jsr     DMCLOSE
DMSLOCF:
        lda     #FNEBAD
        sta     DMERR
; ...and SAY so, for a second and a half. A cartridge with no network is still a
; Dodge 'Em cartridge, but a player who chose a network game is owed the reason
; it started without them -- and it is the one clue a real-cart report carries.
        jsr     CDBLANK
        SAY     1,STTITL
        SAY     8,STNONET
        SAY     10,STALONE
        lda     #90
        sta     CSDLY           ; NOT in X or Y: CDFRAME uses both
DMSLW:  jsr     CDFRAME
        dec     CSDLY
        bne     DMSLW
        jmp     DMSLOC
DMSLOCE:
        sta     DMERR
DMSLOC:
        lda     #0
        sta     DMENT           ; not networked: the plain game
DMHAND:
        lda     DMENT
        and     #DME_NET
        beq     DMHCOLD

; CLEARED AGAIN, HERE, AND THE SECOND TIME IS THE ONE THAT MATTERS.
;
; The clear at DMBENT happens before the session; between it and this handover
; the console opens a socket, reads an appkey and POLLS FOR A PEER -- and that
; poll runs for however long the other player takes to arrive, which is a
; different number of frames on the two consoles. Whatever the boot bank leaves
; in the game's cells is therefore not the same on both, and the game bank is
; entered past $F0CA's sweep precisely so the netcode's cells survive.
;
; Measured before this was here: the two consoles disagreed from their VERY
; FIRST TICK, on $86, by one -- and stayed apart until the repair pressed RESET
; and the game re-seeded itself 49 ticks later. A match that begins by healing
; is a match that began wrong.
;
; It is safe after the seeding rather than before it because the ranges are
; disjoint by construction: this clears $80-$AB, $B5-$BB and $C3-$F8, and every
; cell the netcode owns lives in $AC-$B4, $BC-$C2 or $F9.
        jsr     DMZERO

; ...AND THE SHADOWS ARE LEFT AT IDLE, NOT AT ZERO, which is the clear's one
; sharp edge. DMZERO sweeps $80-$AB, and the four input shadows live in there:
; between it and the first derivation a frame can be drawn in which the game
; reads DMSWB as $00 -- and a zero SWCHB is RESET and SELECT held down and the
; stick shoved in every direction at once (Combat's PORTING.md 4.8). It showed
; up as exactly one idle frame in a hundred and eight, on one console.
        lda     #$FF
        sta     DMSWA
        sta     DMSWB
        sta     DMTR4
        sta     DMTR5

        lda     #BANKG3
        ldy     #DMEN_NET       ; past the clear: we have something to lose
        jmp     DMGOTO
DMHCOLD:
; NOT networked, so take the STOCK path, clear and all. That is what makes
; `make det` mean something: the build it proves byte-identical to the 1980
; cartridge is the one that goes through $F0CA exactly as the cartridge does.
        lda     #BANKG3
        ldy     #DMEN_CLD
        jmp     DMGOTO

; ---------------------------------------------------------------------------
; DMZERO -- clear what the game needs cleared, and nothing the netcode owns.
;
; Counting DOWN from $7F. Counting up from $00 to $FF would be the stock
; sweep's shape and would take the netcode's cells with it; counting down from
; the top of the TIA stops exactly where it should.
; ---------------------------------------------------------------------------
DMZERO:
        lda     #0
        ldx     #$7F
DMBCLR: sta     $00,x           ; the TIA, which the game expects cleared
        dex
        bpl     DMBCLR
        ldx     #$2B            ; $80-$AB, the game's own variables
DMBCL2: sta     $80,x
        dex
        bpl     DMBCL2
        ldx     #$06            ; $B5-$BB, player A's saved block
DMBCL3: sta     $B5,x
        dex
        bpl     DMBCL3
        ldx     #$35            ; $C3-$F8, the six playfield streams
DMBCL4: sta     $C3,x
        dex
        bpl     DMBCL4
        rts

; ---------------------------------------------------------------------------
; DMFALLB -- put the build-time endpoint into path buffer 0.
;
; A character at a time through the cartridge's own path port, because the
; string is in ROM and the buffer is in the cartridge: nothing passes through
; console RAM, which has none to spare.
; ---------------------------------------------------------------------------
DMFALLB:
; ONE STORE PER OPERATION, and no commit.
;
; FH_PATHO and FH_PATHC are in the bit-7-set half of the control page, which is
; the ONE-SHOT half: the data comes from the store itself and there is nothing
; to arm. The arm-then-commit pair belongs to the REGISTERS below $80, and a
; `sta FNCMT` after a one-shot does not complete it -- it commits whatever
; register happened to be armed last, carrying this store's value.
;
; The symptom was not an error. fujinet-pc logged `rs232_open()` and then
; `deviceSpec is empty, returning empty string`, and the relay never saw a
; connection at all.
        lda     #FP_SEL0
        sta     FNRSEL+FH_PATHO
        lda     #FP_RST
        sta     FNRSEL+FH_PATHO
        ldx     #0
DMFB1:  lda     UENDPT,x
        beq     DMFB9
        sta     FNRSEL+FH_PATHC
        inx
        bne     DMFB1
DMFB9:  rts

; ---------------------------------------------------------------------------
; DMOPEN -- N: OPEN the room, in READWRITE.
;
; The devicespec is streamed out of the cartridge's path buffer straight into
; the TX page: FP_TXRAW emits exactly the bytes it holds and this client pads
; nothing, because OPEN takes a counted payload rather than a fixed 256.
; Carry set on success.
; ---------------------------------------------------------------------------
DMOPEN:
        lda     #NETDEV
        sta     FNDEV
        lda     #NCOPEN
        sta     FNCMD
        lda     #2
        sta     FNNPR
        jsr     FNBEG
        lda     #NMRDWR
        jsr     FNPB
        lda     #0              ; translation: none
        jsr     FNPB
        lda     #FP_SEL0
        sta     FNRSEL+FH_PATHO
        lda     #FP_TXRAW
        sta     FNRSEL+FH_PATHO
        jmp     DMGOOK

; ---------------------------------------------------------------------------
; DMHELLO -- say who we are.
;
; ver(1) tv(1) name(2-8). The television standard is between the version and
; the name and that is a payload SHAPE, not a field the relay can skip: a
; console built for PAL and a relay expecting protocol 1 disagree about where
; the name starts.
; ---------------------------------------------------------------------------
DMHELLO:
        lda     #NETDEV
        sta     FNDEV
        lda     #NCWRITE
        sta     FNCMD
        lda     #1
        sta     FNNPR
        jsr     FNBEG
        lda     #DMHLEN
        ldx     #0
        jsr     FNPW            ; ONE two-byte parameter: the length
        lda     #DMHLEN-1
        sta     FNTX
        lda     #WT_HELLO
        sta     FNTX
        lda     #2              ; protocol version
        sta     FNTX
        lda     #DMTVSTD
        sta     FNTX
        ldx     #0
DMHN:   lda     DMNAME,x
        sta     FNTX
        inx
        cpx     #DMNLEN
        bne     DMHN
        jmp     DMGOOK

; ---------------------------------------------------------------------------
; DMSTART -- wait for the relay to pair us, then take the START.
;
; It blocks, and that is right here: there is nothing else for the console to
; do and no simulation to keep running yet. The display-paced poll the netcode
; uses belongs to a match.
; ---------------------------------------------------------------------------
DMSTART:
DMSTW:
        jsr     DMNSTAT         ; how many bytes are waiting? Each poll draws
        bcc     DMSTF           ;   at least one frame inside DMBGO, so this
        cmp     #STARTLEN       ;   loop IS the WAITING screen
        bcc     DMSTW
        bcs     DMSTR
DMSTF:  clc
        rts

DMSTR:
        lda     #NETDEV
        sta     FNDEV
        lda     #NCREAD
        sta     FNCMD
        lda     #1
        sta     FNNPR
        jsr     FNBEG
        lda     #STARTLEN
        ldx     #0
        jsr     FNPW
        jsr     DMBGO
        cmp     #FNEOK
        bne     DMSTF
        jsr     FNACK
        cmp     #FNEOK
        bne     DMSTF

; The payload: len, type, role, seed_lo, seed_hi, delay, variation, opp(8).
        lda     FNRPLY+1
        cmp     #WT_START
        bne     DMSTF
        lda     FNRPLY+2
        sta     DMROLE          ; 0 host, 1 guest
; VALIDATE THE DELAY. Both consoles compute where a record goes from their own
; DMD, so a relay handing out a different one would pair two machines that
; disagree about which tick an input belongs to -- and every checksum would
; mismatch for a reason that is not a desync.
        lda     FNRPLY+5
        cmp     #DMD
        bne     DMSTF
        sec
        rts

; ---------------------------------------------------------------------------
; DMNSTAT -- bytes waiting, in A. Carry set if the answer is trustworthy.
;
; The parameters are (1, 0) and they go through FNPB, which emits each as a
; SIZE byte and then its value. NET STATUS refuses unit 0, and the symptom is
; not an error: it is a plausible zero, for ever.
; ---------------------------------------------------------------------------
DMNSTAT:
        lda     #NETDEV
        sta     FNDEV
        lda     #NCSTAT
        sta     FNCMD
        lda     #2
        sta     FNNPR
        jsr     FNBEG
        lda     #1
        jsr     FNPB
        lda     #0
        jsr     FNPB
        jsr     DMBGO
        cmp     #FNEOK
        bne     DMNSF
        jsr     FNACK
        cmp     #FNEOK
        bne     DMNSF
        lda     FNRPLY+NSDEVST  ; nDevStatus_t; SUCCESS is 1, not 0, and it is
        cmp     #1              ;   the only place a dead socket shows
        bne     DMNSF
; Unsigned, and BOTH bytes: 256 waiting has a low byte of zero.
        lda     FNRPLY+NSAVHI
        bne     DMNSBIG
        lda     FNRPLY+NSAVLO
        sec
        rts
DMNSBIG: lda    #$FF
        sec
        rts
DMNSF:  clc
        rts

; DMGOOK -- launch, and turn both layers of "did it work" into the carry.
DMGOOK:
        jsr     DMBGO
        cmp     #FNEOK
        bne     DMGOF
        jsr     FNACK           ; $06 ACK or $15 NAK: the SERVER's answer, as
        cmp     #FNEOK          ;   opposed to the cartridge's
        bne     DMGOF
        sec
        rts
DMGOF:  clc
        rts

; ---------------------------------------------------------------------------
; DMBGO -- the tail's FNGO, paced by the display instead of by a spin loop.
; Returns A = FNE* (0 = the transaction completed), as FNGO does.
;
; The launch is identical to the tail's and has to be: the next sequence number
; comes from the CARTRIDGE'S OWN persisted ACKSEQ + 1, never a counter in RAM,
; because a console RESET restarts this client without resetting the cartridge.
;
; ONE FRAME BEFORE THE FIRST LOOK. In emulation the cartridge answers inside
; the commit itself, so without it a whole transaction and the next one's setup
; pile into a single frame. On a cartridge the answer takes milliseconds, and
; the frame is where they go.
;
; NOTHING IS COUNTED IN X OR Y. CDFRAME spends both; the frame count lives in
; CSDLY and the quanta in FNCNT. The bounded wait this session used to have was
; counted in a register that FNGO spins on, and on a real cartridge that ended
; it after one poll (PORTING.md 16).
DMBGO:  lda     FNACKS
        clc
        adc     #1
        bne     DMBG1
        lda     #1              ; 0 is reserved as "never used"
DMBG1:  sta     FNSEQ
        ldx     #FR_SEQ
        jsr     FNRW            ; launching it is this single commit
        lda     FNTMO
        sta     FNCNT
DMBG2:  lda     #DMQUANT
        sta     CSDLY
DMBG3:  jsr     CDFRAME
        lda     FNACKS          ; ACKSEQ is published LAST, after the reply
        cmp     FNSEQ
        beq     DMBG5
        dec     CSDLY           ; RAM, not the control page: an RMW is fine
        bne     DMBG3
        dec     FNCNT
        bne     DMBG2
        lda     #FNEWAIT
        rts
DMBG5:  lda     FNERR
        rts

; ---------------------------------------------------------------------------
; DMCLOSE -- N: CLOSE, best effort. No parameters, no payload, and nothing to
; do about a failure: the fallback that called it is already playing alone.
DMCLOSE:
        lda     #NETDEV
        sta     FNDEV
        lda     #NCCLOSE
        sta     FNCMD
        lda     #0
        sta     FNNPR
        jsr     FNBEG
        jmp     DMGOOK

; ---------------------------------------------------------------------------
; The screens. Twelve columns is the whole width, so nothing here is longer.
STTITL: DB      "DODGE EM",0
STNET:  DB      "NET PLAY",0
STCONN: DB      "CONNECTING",0
STWAIT: DB      "WAITING FOR",0
STOPP:  DB      "AN OPPONENT",0
STNONET: DB     "NO NETWORK",0
STALONE: DB     "LOCAL PLAY",0
