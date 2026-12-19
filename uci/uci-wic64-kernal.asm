; UCI WiC64 KERNAL
;
; The stock C64 KERNAL (901227-03) with the tape routines replaced by a WiC64
; for the Ultimate's Command Interface (UCI), so WiC64 programs run on a
; C64 Ultimate, Ultimate 64 or Ultimate-II+ with no WiC64 and no firmware
; changes.
;
; WiC64 programs talk to the WiC64 through the userport ($DD01 data, $DD03
; direction, $DD0D FLAG2 handshake). The relay replaces those accesses in
; the programs it sends with calls to the jump table below. Each WiC64
; request then goes to the relay as one HTTP request over a UCI TCP socket:
;
;   POST /wic64/<mac>/<header> HTTP/1.0
;   Host: <relay>
;   Content-Length: <payload size>
;
;   <payload>
;
; and the reply's body is what the C64 would read from the userport.
;
; LOAD from device 1 (the default device, so LOAD"name") fetches the name as
; a URL, as the WiC64 KERNAL does: LOAD"!START.PRG" uses the default server
; (x.wic64.net/prg/), LOAD"HTTP://HOST/FILE.PRG" any URL.
;
; Tape and OPEN/SAVE on device 1 are gone ("illegal device number").
;
; Assemble with ACME 0.97, with a stock KERNAL (901227-03, 8192 bytes) saved
; as stock.bin next to this file (it isn't included here: it's Commodore's):
;   acme -DRELAY_PORT=80 -o uci-wic64-kernal.bin uci-wic64-kernal.asm
; The relay's host name is in relay_host below (fujinet-relay.m0n.de, port 80).
; Load the result as the KERNAL ROM in the Ultimate's menu, and turn on the
; Command Interface.

!to "uci-wic64-kernal.bin", plain
!cpu 6510

!ifndef RELAY_PORT { RELAY_PORT = 80 }

; UCI registers
uci_ctrl   = $df1c          ; write: 1 push, 2 data accepted, 4 abort, 8 clear error
uci_cmd    = $df1d          ; write: command bytes; read: id ($c9)
uci_data   = $df1e          ; response data
uci_stat   = $df1f          ; status text

; Variables, in the RS232 area of page 2 (no RS232 without a cartridge)
st         = $0293          ; 0 idle, 1 sending, 2 receiving, 3 receiving, socket closed, $ff failed
sock       = $0294          ; TCP socket handle
cnt        = $0295          ; 2 bytes: room left in the current WRITE_SOCKET command (counts down)
hdrn       = $0297          ; request header bytes seen; $80: sending the payload
proto      = $0298          ; 'W', 'R' or 'E'; while reading the reply: position in it
len        = $0299          ; 4 bytes: payload size (6 bytes: the MAC while starting)
rem        = $029d          ; 2 bytes: bytes left in the current READ_SOCKET block
scratch    = $029f          ; (the tape's IRQ save, free with no tape)
waitc      = $02a0          ; uci_push's timeout counter

CMD_MAX    = 880            ; flush the WRITE_SOCKET command at this size (queue: 896)

*=$e000
    !bin "stock.bin"

; ---------------------------------------------------------------- banner
*=$e475, overlay
    !text "    **** UCI WIC64 BASIC V2 ****   "

; ---------------------------------------------------------------- hooks
*=$f38b, overlay                     ; OPEN on device 1 (tape)
    jmp $f713               ; ?ILLEGAL DEVICE NUMBER

*=$f539, overlay                     ; LOAD from device 1
    jmp wic_load

*=$f65f, overlay                     ; SAVE to device 1
    jmp $f713

; ---------------------------------------------------------------- jump table
; Fixed addresses: the relay's patcher calls these. Don't move them.
*=$f72c, overlay
    jmp k_put               ; $f72c  STA $DD01
    jmp k_putx              ; $f72f  STX $DD01
    jmp k_puty              ; $f732  STY $DD01
    jmp k_get               ; $f735  LDA $DD01
    jmp k_getx              ; $f738  LDX $DD01
    jmp k_gety              ; $f73b  LDY $DD01
    jmp k_dir               ; $f73e  STA $DD03
    jmp k_dirx              ; $f741  STX $DD03
    jmp k_diry              ; $f744  STY $DD03
k_flag
    !byte $10               ; $f747  read in place of $DD0D: FLAG2 always set
    !text "UCIW", 1         ; $f748  signature and table version
    jmp k_getbit            ; $f74d  BIT $DD01
    jmp k_close             ; $f750  end the current request

; ---------------------------------------------------------------- entry points
; All keep A, X, Y and the flags, like the instruction they replace, except
; that the reads set N and Z from the byte read (and C: set past the end).

k_putx
    php
    pha
    txa
    jmp put_common
k_puty
    php
    pha
    tya
    jmp put_common
k_put
    php
    bit hdrn                ; sending the payload: straight into the command
    bpl k_put_slow
    sta uci_cmd
    dec cnt
    beq +
    plp
    rts
+   pha
    lda cnt+1
    beq ++                  ; full
    dec cnt+1
    pla
    plp
    rts
++  pla
    plp
    php
    pha
    txa
    pha
    tya
    pha
    jsr write_flush
    jsr write_start
    pla
    tay
    pla
    tax
    pla
    plp
    rts
k_put_slow
    pha
put_common
    sta scratch
    txa
    pha
    tya
    pha
    lda scratch
    jsr do_put
    pla
    tay
    pla
    tax
    pla
    plp
    rts

k_dirx
    php
    pha
    txa
    jmp dir_common
k_diry
    php
    pha
    tya
    jmp dir_common
k_dir
    php
    pha
dir_common
    sta scratch
    txa
    pha
    tya
    pha
    lda scratch
    beq +
    jsr begin_request       ; output: the C64 is about to send
    jmp ++
+   jsr end_request         ; input: the C64 wants the reply
++  pla
    tay
    pla
    tax
    pla
    plp
    rts

k_getx
    jsr k_get
    tax
    rts
k_gety
    jsr k_get
    tay
    rts
k_getbit
    pha
    jsr k_get
    pla
    rts

k_get
    lda rem                 ; bytes left in the block: straight from the reply
    bne +
    lda rem+1
    beq k_get_slow
    dec rem+1
+   dec rem
    lda uci_data
    clc
    rts
k_get_slow
    txa
    pha
    tya
    pha
    jsr body_byte
    sta scratch
    pla
    tay
    pla
    tax
    lda scratch             ; sets N and Z; C from body_byte survives
    rts

k_close
    pha
    txa
    pha
    tya
    pha
    jsr close_sock
    lda #0
    sta st
    pla
    tay
    pla
    tax
    pla
    rts

; ---------------------------------------------------------------- requests

begin_request
    lda st
    cmp #1
    bne +
    rts                     ; already sending
+   jsr close_sock
    lda #$ff
    sta st
    ; the MAC address names this machine to the relay
    jsr uci_start
    lda #3
    sta uci_cmd
    lda #4                  ; GET_NETADDR
    sta uci_cmd
    lda #0
    sta uci_cmd
    jsr uci_push
    bcc +
    jmp .fail
+   ldx #0
-   lda uci_data
    sta len,x
    inx
    cpx #6
    bne -
    jsr uci_accept
    ; open the socket to the relay
    jsr uci_start
    lda #3
    sta uci_cmd
    lda #7                  ; OPEN_TCP
    sta uci_cmd
    lda #<RELAY_PORT
    sta uci_cmd
    lda #>RELAY_PORT
    sta uci_cmd
    ldx #0
-   lda relay_host,x
    sta uci_cmd
    beq +
    inx
    bne -
+   jsr uci_push
    bcs .fail
    lda uci_stat
    cmp #'0'
    bne .fail_accept
    lda uci_stat
    cmp #'0'
    bne .fail_accept
    lda uci_data
    sta sock
    jsr uci_accept
    ; POST /wic64/<mac>/
    jsr write_start
    ldx #0
-   lda post_text,x
    beq +
    jsr emit
    inx
    bne -
+   ldx #0
-   lda len,x
    jsr emit_hex
    inx
    cpx #6
    bne -
    lda #'/'
    jsr emit
    lda #0
    sta hdrn
    sta proto
    sta rem
    sta rem+1
    ldx #3
-   sta len,x
    dex
    bpl -
    lda #1
    sta st
    rts
.fail_accept
    jsr uci_accept
.fail
    lda #$ff
    sta st
    rts

; one byte from the C64
do_put
    ldx st
    cpx #1
    beq +
    pha
    jsr begin_request       ; a byte with no direction change first
    pla
    ldx st
    cpx #1
    beq +
    rts                     ; no connection: the byte is lost
+   ldx hdrn
    bpl +
    jmp emit                ; $80: header done, a payload byte
+
    ; a header byte: into the path in hex, and the payload size from it
    cpx #0
    bne +
    sta proto
+   pha
    jsr emit_hex
    pla
    ldx proto
    cpx #'W'
    bne .not_w
    ; 'W' lo hi cmd: size includes the 4 header bytes
    ldx hdrn
    cpx #1
    bne +
    sta len
+   cpx #2
    bne +
    sta len+1
+   inc hdrn
    lda hdrn
    cmp #4
    bne .done
    sec
    lda len
    sbc #4
    sta len
    lda len+1
    sbc #0
    sta len+1
    bcs .hdr_done
    lda #0                  ; a size under 4
    sta len
    sta len+1
    jmp .hdr_done
.not_w
    ; 'R' cmd lo hi, 'E' cmd b0 b1 b2 b3
    ldx hdrn
    cpx #2
    bcc +
    cpx #6
    bcs +
    sta len-2,x
+   inc hdrn
    lda hdrn
    ldx proto
    cpx #'E'
    beq +
    cmp #4
    bne .done
    beq .hdr_done
+   cmp #6
    bne .done
.hdr_done
    ; the rest of the HTTP request header
    ldx #0
-   lda http_text,x
    beq +
    jsr emit
    inx
    bne -
+   ldx #0
-   lda relay_host,x
    beq +
    jsr emit
    inx
    bne -
+   ldx #0
-   lda length_text,x
    beq +
    jsr emit
    inx
    bne -
+   jsr emit_decimal
    ldx #0
-   lda end_text,x
    beq +
    jsr emit
    inx
    bne -
+   lda #$80
    sta hdrn
.done
    rts

; the C64 wants the reply: send the request, skip the HTTP header
end_request
    lda st
    cmp #1
    beq +
    rts
+   jsr write_flush
    lda #2
    sta st
    lda #0
    sta rem
    sta rem+1
    sta hdrn
    sta proto               ; position in the reply
    ldy #0                  ; CR/LF in a row
-   jsr sock_byte
    bcs .eof
    ldx proto               ; count up to 255 and stay there: routers add
    inx                     ; hundreds of bytes of headers, and a count
    beq +                   ; that wrapped would check the status again
    stx proto
+   cpx #10                 ; "HTTP/1.0 200": the status's first digit
    bne +
    cmp #'2'
    bne .eof                ; not 2xx: no reply for the program
+   cmp #13
    beq .cr
    cmp #10
    beq .lf
    ldy #0
    beq -
.cr iny
    bne -
.lf iny
    cpy #4
    bne -
    rts
.eof
    lda #3
    sta st
    rts

; next byte of the reply's body; C set past the end
body_byte
    lda st
    cmp #2
    bne +
    jmp sock_byte
+   lda #0
    sec
    rts

; ---------------------------------------------------------------- writing
; The request goes out in WRITE_SOCKET commands: 3 $11 handle data...

write_start
    jsr uci_start
    lda #3
    sta uci_cmd
    lda #$11
    sta uci_cmd
    lda sock
    sta uci_cmd
    lda #<CMD_MAX
    sta cnt
    lda #>CMD_MAX
    sta cnt+1
    rts

write_flush
    lda cnt
    cmp #<CMD_MAX
    bne +
    lda cnt+1
    cmp #>CMD_MAX
    beq ++                  ; nothing written
+   jsr uci_push
    jsr uci_accept
++  rts

; A to the command, flushing when full
emit
    sta uci_cmd
    dec cnt
    bne .room
    pha
    lda cnt+1
    beq +
    dec cnt+1
    pla
.room
    rts
+   txa
    pha
    tya
    pha
    jsr write_flush
    jsr write_start
    pla
    tay
    pla
    tax
    pla
    rts

emit_hex
    pha
    lsr
    lsr
    lsr
    lsr
    jsr .digit
    pla
    and #$0f
.digit
    cmp #10
    bcc +
    adc #'a'-10-1
    jmp emit
+   adc #'0'
    jmp emit

; ---------------------------------------------------------------- reading

; next byte from the socket; C set when it has closed or stopped answering
sock_byte
    lda rem
    ora rem+1
    bne .have
    lda st
    cmp #3
    beq .closed
    jsr read_block
    bcs .closed
.have
    lda rem
    bne +
    dec rem+1
+   dec rem
    lda uci_data
    clc
    rts
.closed
    lda #3
    sta st
    lda #0
    sec
    rts

; READ_SOCKET until data arrives, the socket closes or 10 seconds pass
read_block
    lda #0
    sta rem                 ; frames waited, until the reply's count
    sta rem+1
.again
    jsr uci_accept
    jsr uci_start
    lda #3
    sta uci_cmd
    lda #$10                ; READ_SOCKET
    sta uci_cmd
    lda sock
    sta uci_cmd
    lda #<512
    sta uci_cmd
    lda #>512
    sta uci_cmd
    jsr uci_push
    bcs .gone
    lda uci_data
    sta scratch
    lda uci_data
    tax
    bmi +                   ; $ffff (-1): no data yet
    ora scratch
    beq +
    stx rem+1
    lda scratch
    sta rem
    clc
    rts
+   lda uci_stat            ; "01,CONNECTION CLOSED BY HOST"
    cmp #'0'
    bne +
    lda uci_stat
    cmp #'1'
    beq .gone
+   jsr wait_frame
    inc rem
    bne .again
    inc rem+1
    lda rem+1
    cmp #2                  ; 512 frames
    bcc .again
.gone
    jsr uci_accept
    lda #0
    sta rem
    sta rem+1
    sec
    rts


; ---------------------------------------------------------------- UCI

close_sock
    lda st
    beq ++
    cmp #$ff
    beq ++
    jsr uci_start
    lda #3
    sta uci_cmd
    lda #9                  ; CLOSE_SOCKET
    sta uci_cmd
    lda sock
    sta uci_cmd
    jsr uci_push
    jsr uci_accept
++  rts


; get the interface idle and ready for a command
uci_start
    ldx #0
-   lda uci_ctrl
    and #$38                ; state and error
    beq ++
    and #$08
    beq +
    lda #8                  ; clear error
    sta uci_ctrl
+   lda #2                  ; data accepted
    sta uci_ctrl
    dex
    bne -
    lda #4                  ; abort
    sta uci_ctrl
++  rts

; push the command, wait while busy; C set on timeout or error
uci_push
    lda #1
    sta uci_ctrl
    lda #12                 ; about 10 seconds
    sta waitc
    ldy #0
    ldx #0
-   lda uci_ctrl
    and #$30
    cmp #$10
    bne +
    dex
    bne -
    dey
    bne -
    dec waitc
    bne -
    sec
    rts
+   lda uci_ctrl
    and #$08
    cmp #$08                ; C = error
    rts

uci_accept
    lda #2
    sta uci_ctrl
    rts

code_end
!if code_end > $fb8e {
    !error "code runs into $fb8e (used by SAVE to disk)"
}

; ---------------------------------------------------------------- LOAD
; after the part of the tape code SAVE to disk still uses ($fb8e-$fb96)
*=$fb97, overlay

; LOAD"url" from device 1: a legacy WiC64 HTTP GET, as the WiC64 KERNAL does
wic_load
    jsr $f5af               ; SEARCHING FOR name
    jsr $f5d2               ; LOADING
    lda #$ff
    jsr k_dir
    lda #'W'
    jsr k_put
    lda $b7
    clc
    adc #4
    jsr k_put
    lda #0
    jsr k_put
    lda #1                  ; HTTP GET
    jsr k_put
    ldy #0
-   cpy $b7
    beq +
    lda ($bb),y
    jsr petscii_to_ascii
    jsr k_put
    iny
    bne -
+   lda #0
    jsr k_dir
    jsr k_get               ; dummy
    jsr k_get               ; size, high byte first
    tax
    jsr k_get
    tay
    jsr k_get               ; load address
    bcs .notfound
    sta $c1
    cpx #0                  ; "!0", "!E": an error
    bne +
    cpy #2
    bne +
    cmp #'!'
    beq .notfound
+
    jsr k_get
    bcs .notfound
    sta $c2
    lda $b9                 ; secondary address 0: load to $c3/$c4
    bne +
    lda $c3
    sta $c1
    lda $c4
    sta $c2
+   lda $c1
    sta $ae
    lda $c2
    sta $af
    ldy #0
-   jsr k_get
    bcs +
    sta ($ae),y
    inc $ae
    bne -
    inc $af
    bne -
+   jsr k_close
    jmp $f5a9               ; CLC, end address in X/Y
.notfound
    jsr k_close
    jmp $f704               ; ?FILE NOT FOUND

petscii_to_ascii
    cmp #$41
    bcc ++
    cmp #$5b
    bcs +
    ora #$20                ; a-z
    rts
+   cmp #$c1
    bcc ++
    cmp #$db
    bcs ++
    and #$7f                ; A-Z
++  rts

; ---------------------------------------------------------------- moved here for room

; len (32 bits) in decimal
emit_decimal
    ldy #0                  ; digits on the stack
-   lda #0                  ; len = len / 10, A = remainder
    ldx #32
--  asl len
    rol len+1
    rol len+2
    rol len+3
    rol
    cmp #10
    bcc +
    sbc #10
    inc len
+   dex
    bne --
    pha
    iny
    lda len
    ora len+1
    ora len+2
    ora len+3
    bne -
-   pla
    ora #'0'
    jsr emit
    dey
    bne -
    rts

wait_frame
-   lda $d012
    bne -
-   lda $d012
    beq -
    rts

; ---------------------------------------------------------------- text

post_text
    !text "POST /wic64/", 0
http_text
    !text " HTTP/1.0", 13, 10, "Host: ", 0
length_text
    !text 13, 10, "Content-Length: ", 0
end_text
    !text 13, 10, 13, 10, 0

!ifndef RELAY_HOST_TEST {
relay_host
    !text "fujinet-relay.m0n.de", 0
} else {
relay_host
    !text "127.0.0.1", 0
}

load_end
!if load_end > $fcd1 {
    !error "LOAD code runs into $fcd1 (used by SAVE to disk)"
}
