; dmboot.asm -- bank 4: cold start, and (later) the session.
;
; DMCOLD in the fixed tail arms the cartridge and enters here. For now this
; bank does the one thing it must: hand the console to the game, cold and NOT
; networked, by entering G3 at its cold path.
;
; That order is deliberate and it is what makes `make det` possible. Combat's
; PORTING.md 4.13 puts it as a rule -- A CARTRIDGE WITH NO SERVER IS STILL A
; DODGE 'EM CARTRIDGE -- and the gate that proves this build plays exactly like
; the 1980 ROM depends on the un-networked path being the plain one rather than
; a special case bolted on afterwards. The session will be added in FRONT of
; this handover, not around it, and every way it can fail will end up here.

        CPU     6502
        INCLUDE "vcs.inc"
        INCLUDE "fujinet.inc"
        INCLUDE "cfg.inc"
        INCLUDE "dmdefs.inc"
        INCLUDE "tail.inc"

        ORG     $1000

; The entry dispatcher, the same shape every bank has. This one has a single
; entry, so Y is ignored.
        jmp     DMBOOT

DMBOOT:
; SEED THE EVICTED BLOCK.
;
; Stock clears $80-$FF at cold start -- $F0D1's `STA $00,X` sweeps the whole
; page -- and player B's saved state at $BC-$C2 comes out of that as zero. In
; this build those seven bytes live in a cartridge text plane, and the sweep
; cannot reach them: it writes RAM, and the plane is not RAM.
;
; Nothing else will do it either. The dot bitmap at $AC-$B4 is seeded by the
; game's own LF032, whose store is patched to a poke -- but $BC-$C2 has no
; initialiser of its own in the game, because the cold clear WAS its
; initialiser. So it is one here.
;
; Found by `make det`: the plane came up holding $FF where stock held $00, and
; the two builds diverged on the first frame that read it.
;
; ALL OF IT, NOT JUST $BC-$C2: the dot bitmap (DMDOTS, what stock clears at
; $AC-$B4) and DMSAVB+0..8, which takes in the spare $1AF7 and DMDIFF. On a
; real cartridge booted from the Lobby or CONFIG the plane holds whatever their
; last screen put in rows 16-20 -- a different screen on each console -- and
; MAME, which loads the ROM cold, never shows that. Each poke compares first,
; so a cell that already holds zero costs four cycles.
        ldx     #8
DMSEED: lda     #0
        jsr     DMPOKED
        lda     #0
        jsr     DMPOKEB
        dex
        bpl     DMSEED

; DMENT was zeroed by DMCOLD, so the game starts un-networked: no DME_NET, no
; role, no tick. Nothing here may write DMENT's other bits before the session
; exists, because a half-set flag is worse than a clear one.
        jmp     DMBENT          ; the session; every failure in it lands at
                                ;   DMSLOC, which hands over un-networked

        INCLUDE "dmpoke.inc"
        INCLUDE "dmdisp.inc"
        INCLUDE "dmappk.inc"
        INCLUDE "dmsess.inc"
        INCLUDE "playername.inc"
        INCLUDE "endpoint.inc"

        END
