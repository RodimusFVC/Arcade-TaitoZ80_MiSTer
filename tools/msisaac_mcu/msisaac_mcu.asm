; msisaac_mcu.asm - Metal Soldier Isaac II (Taito 1985) protection MCU, game part, for the Taito 68705P5 MCU
; framework (reset 0570, host interrupt 0618, read / write protocol, ROM checksum handshake). Copyright (C) 2026
; Rodimus. MIT licence (fleet header in the core). The framework bytes (0420-073F, 0760-077F, 07F8-07FF) are NOT in
; this file: tools/build_image.py takes them from the user's Legend of Kage MCU (lkage.zip a54-09.53), and the
; game's public knapsack table (T, 0300-039F) from the user's msisaac.zip (a34_11.bin @ 1DEF).
;
; Framework contract (shared by the four dumped sibling MCUs, decoded 2026-12-12):
;   host byte b7 = 1, then a data byte: RAM[cmd & 7F] = data (RAM below $1D locked by [0780] = FF)
;   host byte 00-0F: JMP to function N (table 0740 + 2N, big-endian); the function returns the reply in A (rts)
;   host byte 10-7F: reply RAM[cmd] if the bitmap at 0760 allows it ($40-$49 are readable)
;   first host byte after reset: the MCU replies with the 8-bit sum of 0080-0737 + 07F8-07FF (msisaac checks CA)
;   RAM $10-$1F belong to the framework; the stack grows down from $7F.
; Game RAM (host writes): $30 joystick nibble (fn2), $30 / $31 walker codes (fn5), $33 arm quotient (fn7),
;   $34 knock-back grid index (fn4), $3F game-start clear, $40-$47 knapsack sum (fn14), read back $40-$42.

        cpu     6805

; ---------------------------------------------------------------- our RAM ($48-$5F)
W       equ     $48             ; 8 bytes: fn14 working remainder (little-endian, as the host's sum)
CODE    equ     $50             ; fn14: candidate stage byte (Gray code state)
G       equ     $51             ; fn14: Gray step 1..255
CD      equ     $52             ; fn14: candidate E1CD
CE      equ     $53             ; fn14: candidate E1CE
DIRS    equ     $54             ; fn2: last direction (kept for the "no direction" nibbles)
CI      equ     $55             ; fn14: combination index
TMP     equ     $56

T       equ     $0300           ; public table, 20 x 8 bytes little-endian (filled by build_image.py)
NCOMBO  equ     32

        org     $0080

; ---------------------------------------------------------------- fn14: knapsack decode
; The host sent S = sum of T[c] over the set bits c of its 20-bit value {E1CE[3:0], E1CD, E1CC} (bits 0-7 = E1CC,
; 8-15 = E1CD, 16-19 = E1CE) into $40-$47 and reads $40-$42 back as E1CC, E1CD, E1CE. The game only ever writes
; E1CD = 0 / 1 and E1CE = fn1's reply or 1, so: for each (E1CD, E1CE) pair (likely first, then E1CE 4-15) remove
; their entries from S, then walk the 256 values of E1CC in Gray-code order (one 8-byte add or subtract per step)
; until the remainder is 0. Exact for every value the game can produce (Taito's MCU inverts it with a private key).
FN14:   clr     CI
F14C:   ldx     CI
        cpx     #NCOMBO
        bcs     F14GO
        jmp     F14NO
F14GO:  lda     COMBD,x
        sta     CD
        lda     COMBE,x
        sta     CE
        ldx     #7
F14CP:  lda     $40,x           ; W = S
        sta     W,x
        decx
        bpl     F14CP
        brclr   0,CD,F14ND
        ldx     #8*8            ; E1CD bit 0 = T[8]
        jsr     WSUB
F14ND:  lda     CE
        sta     TMP
        ldx     #16*8           ; E1CE bits 0-3 = T[16..19]
F14EL:  lsr     TMP
        bcc     F14EN
        jsr     WSUB
F14EN:  txa
        add     #8
        tax
        cpx     #20*8
        bcs     F14EL
        clr     CODE
        jsr     WZERO
        beq     F14OK
        lda     #1
        sta     G
F14G:   lda     G               ; bit to flip = lowest set bit of G
        clrx
F14Z:   lsra
        bcs     F14ZD
        incx
        bra     F14Z
F14ZD:  lda     BITS,x
        sta     TMP
        txa
        lsla
        lsla
        lsla
        tax                     ; X = 8 * bit
        lda     CODE
        and     TMP
        beq     F14S
        lda     CODE
        eor     TMP
        sta     CODE
        jsr     WADD
        bra     F14T
F14S:   lda     CODE
        ora     TMP
        sta     CODE
        jsr     WSUB
F14T:   jsr     WZERO
        beq     F14OK
        inc     G
        bne     F14G
        inc     CI
        bra     F14C
F14OK:  lda     CODE
        sta     $40
        lda     CD
        sta     $41
        lda     CE
        sta     $42
        clra
        rts
F14NO:  clr     $40             ; not a value the game can produce
        clr     $41
        clr     $42
        clra
        rts

; W -= T[X/8] (X = 8 * entry), W += T[X/8], Z = (W == 0); X is preserved
WSUB:   lda     W+0
        sub     T+0,x
        sta     W+0
        lda     W+1
        sbc     T+1,x
        sta     W+1
        lda     W+2
        sbc     T+2,x
        sta     W+2
        lda     W+3
        sbc     T+3,x
        sta     W+3
        lda     W+4
        sbc     T+4,x
        sta     W+4
        lda     W+5
        sbc     T+5,x
        sta     W+5
        lda     W+6
        sbc     T+6,x
        sta     W+6
        lda     W+7
        sbc     T+7,x
        sta     W+7
        rts
WADD:   lda     W+0
        add     T+0,x
        sta     W+0
        lda     W+1
        adc     T+1,x
        sta     W+1
        lda     W+2
        adc     T+2,x
        sta     W+2
        lda     W+3
        adc     T+3,x
        sta     W+3
        lda     W+4
        adc     T+4,x
        sta     W+4
        lda     W+5
        adc     T+5,x
        sta     W+5
        lda     W+6
        adc     T+6,x
        sta     W+6
        lda     W+7
        adc     T+7,x
        sta     W+7
        rts
WZERO:  lda     W+0
        ora     W+1
        ora     W+2
        ora     W+3
        ora     W+4
        ora     W+5
        ora     W+6
        ora     W+7
        rts

; ---------------------------------------------------------------- fn2: joystick -> direction
; $30 = the host's debounced joystick nibble (active low: b0 left, b1 right, b2 down, b3 up; P2's on a cocktail
; cabinet). Reply = 8-way direction 0 = up, clockwise (the host turns its body direction E199 toward it); nibbles
; with no direction keep the last reply.
FN2:    lda     $30
        and     #$0F
        tax
        lda     DIRTB,x
        bmi     FN2K
        sta     DIRS
FN2K:   lda     DIRS
        rts

; ---------------------------------------------------------------- fn7: arm sector
; $33 = q = |dx| * 32 / |dy| (8 bits; the host skips the call when q >= 256 and uses row 0). Reply = row 0..6 of
; its 7-row sprite tables, row 0 horizontal .. row 6 vertical. Thresholds = tan of the 15-degree sector edges x 32
; (#unverified guess: 4, 13, 25, 42, 77, 243).
FN7:    lda     $33
        clrx
FN7L:   cmp     ARMTH,x
        bcs     FN7D
        incx
        cpx     #6
        bne     FN7L
FN7D:   txa
        eor     #$FF
        add     #7                ; reply = 6 - index
        rts

; ---------------------------------------------------------------- fn1: players
; Called at a START1 game start (one credit taken; START2 = 2 credits sets E1CE = 1 without the MCU); the reply goes
; to E1CE, whose every use is "nonzero = two-player game" (2UP, PLAYER-n, P2 turns). So a 1-player start = 0. (The
; player-switch call at 4CCA stores the reply in E1F7, which is overwritten before it is read.)
FN1:    clra
        rts

; ---------------------------------------------------------------- fn4: knock-back direction
; $34 = 9 * (u + 4) + (l + 4): the push along E1A0 (u, + = up) and E1A1 (l, + = left), clamped to -4..4 by the host.
; Reply = its direction in fn2's ring (table from gen_fn4.py); no push keeps the last direction.
FN4:    lda     $34
        cmp     #81
        bcc     FN4K
        tax
        lda     KBTAB,x
        bmi     FN4K
        sta     DIRS
FN4K:   lda     DIRS
        rts

; ---------------------------------------------------------------- fn5: enemy walker facing (provisional)
; $30 = the walker's current direction code (1, 2, 4, 8), $31 = 3 - bit index of the candidate code (0..3); the reply
; picks one of 4 facing sprites in the stage's group (B668 + 16 * (E1CC & 3) + 4 * reply). #unverified: identity
; (the groups' sprite order differs per stage; to be checked on screen).
FN5:    lda     $31
        and     #3
        rts
STUB:   clra                    ; fn9, fn10 (replies ignored by the host) and unused slots
        rts

; ---------------------------------------------------------------- tables
DIRTB:  db      $FF,2,6,$FF, 0,1,7,0, 4,3,5,4, $FF,2,6,$FF
ARMTH:  db      4,13,25,42,77,243
KBTAB:
        include "fn4tab.inc"
BITS:   db      $01,$02,$04,$08,$10,$20,$40,$80
COMBD:  db      0,0,1,1,0,1,0,1
        db      0,1,0,1,0,1,0,1,0,1,0,1,0,1,0,1,0,1,0,1,0,1,0,1
COMBE:  db      1,0,1,0,2,2,3,3
        db      4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13,14,14,15,15
PAD:    db      0               ; checksum balance (build_image.py sets it so the sum is CA)
CODEND:

        if      CODEND > T
          error "code overruns the public table at 0300"
        endif

        org     T
        db      160 dup (0)     ; public table placeholder (from the user's msisaac.zip)

; ---------------------------------------------------------------- function table (0740) and config (0780)
        org     $0740
        fdb     $0570, FN1, FN2, STUB, FN4, FN5, STUB, FN7
        fdb     STUB, STUB, STUB, STUB, STUB, STUB, FN14, STUB
        org     $0780
        db      $FF, $00        ; lock host writes below $1D; no command XOR key
