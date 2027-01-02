Unit opl3;

{$MODE ObjFPC}{$H+}

(*
 * Port of the Nuked OPL3 emulator (opl/opl3.c in Crispy Doom, version 1.8)
 *
 * Copyright (C) 2013-2018 Alexey Khokholov (Nuke.YKT)
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License
 * as published by the Free Software Foundation; either version 2
 * of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 *  Thanks:
 *      MAME Development Team(Jarek Burczynski, Tatsuyuki Satoh):
 *          Feedback and Rhythm part calculation information.
 *      forums.submarine.org.uk(carbon14, opl3):
 *          Tremolo and phase generator calculation information.
 *      OPLx decapsulated(Matthew Gambrell, Olli Niemitalo):
 *          OPL2 ROMs.
 *      siliconpr0n.org(John McMaster, digshadow):
 *          YMF262 and VRC VII decaps and die shots.
 *)

// This code relies on integers that wrap around like in C, and it is called
// about 1.8 million times per second -> no checks, always optimized.
{$R-}{$Q-}{$S-}
{$OPTIMIZATION LEVEL3}

Interface

Const
  OPL_WRITEBUF_SIZE = 1024;
  OPL_WRITEBUF_DELAY = 2;

Type
  Popl3_slot = ^opl3_slot;
  Popl3_channel = ^opl3_channel;
  Popl3_chip = ^opl3_chip;

  opl3_slot = Record
    channel: Popl3_channel;
    chip: Popl3_chip;
    _out: Int16;
    fbmod: Int16;
    _mod: PInt16;
    prout: Int16;
    eg_rout: Int16;
    eg_out: Int16;
    eg_inc: UInt8;
    eg_gen: UInt8;
    eg_rate: UInt8;
    eg_ksl: UInt8;
    trem: PByte;
    reg_vib: UInt8;
    reg_type: UInt8;
    reg_ksr: UInt8;
    reg_mult: UInt8;
    reg_ksl: UInt8;
    reg_tl: UInt8;
    reg_ar: UInt8;
    reg_dr: UInt8;
    reg_sl: UInt8;
    reg_rr: UInt8;
    reg_wf: UInt8;
    key: UInt8;
    pg_reset: UInt32;
    pg_phase: UInt32;
    pg_phase_out: UInt16;
    slot_num: UInt8;
  End;

  opl3_channel = Record
    slots: Array[0..1] Of Popl3_slot;
    pair: Popl3_channel;
    chip: Popl3_chip;
    _out: Array[0..3] Of PInt16;
    chtype: UInt8;
    f_num: UInt16;
    block: UInt8;
    fb: UInt8;
    con: UInt8;
    alg: UInt8;
    ksv: UInt8;
    cha, chb: UInt16;
    ch_num: UInt8;
  End;

  opl3_writebuf = Record
    time: UInt64;
    reg: UInt16;
    data: UInt8;
  End;

  opl3_chip = Record
    channel: Array[0..17] Of opl3_channel;
    slot: Array[0..35] Of opl3_slot;
    timer: UInt16;
    eg_timer: UInt64;
    eg_timerrem: UInt8;
    eg_state: UInt8;
    eg_add: UInt8;
    newm: UInt8;
    nts: UInt8;
    rhy: UInt8;
    vibpos: UInt8;
    vibshift: UInt8;
    tremolo: UInt8;
    tremolopos: UInt8;
    tremoloshift: UInt8;
    noise: UInt32;
    zeromod: Int16;
    mixbuff: Array[0..1] Of Int32;
    rm_hh_bit2: UInt8;
    rm_hh_bit3: UInt8;
    rm_hh_bit7: UInt8;
    rm_hh_bit8: UInt8;
    rm_tc_bit3: UInt8;
    rm_tc_bit5: UInt8;
    //OPL3L
    rateratio: Int32;
    samplecnt: Int32;
    oldsamples: Array[0..1] Of Int16;
    samples: Array[0..1] Of Int16;

    writebuf_samplecnt: UInt64;
    writebuf_cur: UInt32;
    writebuf_last: UInt32;
    writebuf_lasttime: UInt64;
    writebuf: Array[0..OPL_WRITEBUF_SIZE - 1] Of opl3_writebuf;
  End;

  // buf / sndptr: 16 bit signed, stereo -> 2 values per sample
Procedure OPL3_Generate(chip: Popl3_chip; buf: PInt16);
Procedure OPL3_GenerateResampled(chip: Popl3_chip; buf: PInt16);
Procedure OPL3_Reset(chip: Popl3_chip; samplerate: UInt32);
Procedure OPL3_WriteReg(chip: Popl3_chip; reg: UInt16; v: UInt8);
Procedure OPL3_WriteRegBuffered(chip: Popl3_chip; reg: UInt16; v: UInt8);
Procedure OPL3_GenerateStream(chip: Popl3_chip; sndptr: PInt16; numsamples: UInt32);

Implementation

Const
  RSM_FRAC = 10;

  // Channel types
  ch_2op = 0;
  ch_4op = 1;
  ch_4op2 = 2;
  ch_drum = 3;

  // Envelope key types
  egk_norm = $01;
  egk_drum = $02;

  // Envelope states
  envelope_gen_num_attack = 0;
  envelope_gen_num_decay = 1;
  envelope_gen_num_sustain = 2;
  envelope_gen_num_release = 3;

  //
  // logsin table
  //
  logsinrom: Array[0..255] Of UInt16 = (
    $859, $6C3, $607, $58B, $52E, $4E4, $4A6, $471,
    $443, $41A, $3F5, $3D3, $3B5, $398, $37E, $365,
    $34E, $339, $324, $311, $2FF, $2ED, $2DC, $2CD,
    $2BD, $2AF, $2A0, $293, $286, $279, $26D, $261,
    $256, $24B, $240, $236, $22C, $222, $218, $20F,
    $206, $1FD, $1F5, $1EC, $1E4, $1DC, $1D4, $1CD,
    $1C5, $1BE, $1B7, $1B0, $1A9, $1A2, $19B, $195,
    $18F, $188, $182, $17C, $177, $171, $16B, $166,
    $160, $15B, $155, $150, $14B, $146, $141, $13C,
    $137, $133, $12E, $129, $125, $121, $11C, $118,
    $114, $10F, $10B, $107, $103, $0FF, $0FB, $0F8,
    $0F4, $0F0, $0EC, $0E9, $0E5, $0E2, $0DE, $0DB,
    $0D7, $0D4, $0D1, $0CD, $0CA, $0C7, $0C4, $0C1,
    $0BE, $0BB, $0B8, $0B5, $0B2, $0AF, $0AC, $0A9,
    $0A7, $0A4, $0A1, $09F, $09C, $099, $097, $094,
    $092, $08F, $08D, $08A, $088, $086, $083, $081,
    $07F, $07D, $07A, $078, $076, $074, $072, $070,
    $06E, $06C, $06A, $068, $066, $064, $062, $060,
    $05E, $05C, $05B, $059, $057, $055, $053, $052,
    $050, $04E, $04D, $04B, $04A, $048, $046, $045,
    $043, $042, $040, $03F, $03E, $03C, $03B, $039,
    $038, $037, $035, $034, $033, $031, $030, $02F,
    $02E, $02D, $02B, $02A, $029, $028, $027, $026,
    $025, $024, $023, $022, $021, $020, $01F, $01E,
    $01D, $01C, $01B, $01A, $019, $018, $017, $017,
    $016, $015, $014, $014, $013, $012, $011, $011,
    $010, $00F, $00F, $00E, $00D, $00D, $00C, $00C,
    $00B, $00A, $00A, $009, $009, $008, $008, $007,
    $007, $007, $006, $006, $005, $005, $005, $004,
    $004, $004, $003, $003, $003, $002, $002, $002,
    $002, $001, $001, $001, $001, $001, $001, $001,
    $000, $000, $000, $000, $000, $000, $000, $000
    );

  //
  // exp table
  //
  exprom: Array[0..255] Of UInt16 = (
    $7FA, $7F5, $7EF, $7EA, $7E4, $7DF, $7DA, $7D4,
    $7CF, $7C9, $7C4, $7BF, $7B9, $7B4, $7AE, $7A9,
    $7A4, $79F, $799, $794, $78F, $78A, $784, $77F,
    $77A, $775, $770, $76A, $765, $760, $75B, $756,
    $751, $74C, $747, $742, $73D, $738, $733, $72E,
    $729, $724, $71F, $71A, $715, $710, $70B, $706,
    $702, $6FD, $6F8, $6F3, $6EE, $6E9, $6E5, $6E0,
    $6DB, $6D6, $6D2, $6CD, $6C8, $6C4, $6BF, $6BA,
    $6B5, $6B1, $6AC, $6A8, $6A3, $69E, $69A, $695,
    $691, $68C, $688, $683, $67F, $67A, $676, $671,
    $66D, $668, $664, $65F, $65B, $657, $652, $64E,
    $649, $645, $641, $63C, $638, $634, $630, $62B,
    $627, $623, $61E, $61A, $616, $612, $60E, $609,
    $605, $601, $5FD, $5F9, $5F5, $5F0, $5EC, $5E8,
    $5E4, $5E0, $5DC, $5D8, $5D4, $5D0, $5CC, $5C8,
    $5C4, $5C0, $5BC, $5B8, $5B4, $5B0, $5AC, $5A8,
    $5A4, $5A0, $59C, $599, $595, $591, $58D, $589,
    $585, $581, $57E, $57A, $576, $572, $56F, $56B,
    $567, $563, $560, $55C, $558, $554, $551, $54D,
    $549, $546, $542, $53E, $53B, $537, $534, $530,
    $52C, $529, $525, $522, $51E, $51B, $517, $514,
    $510, $50C, $509, $506, $502, $4FF, $4FB, $4F8,
    $4F4, $4F1, $4ED, $4EA, $4E7, $4E3, $4E0, $4DC,
    $4D9, $4D6, $4D2, $4CF, $4CC, $4C8, $4C5, $4C2,
    $4BE, $4BB, $4B8, $4B5, $4B1, $4AE, $4AB, $4A8,
    $4A4, $4A1, $49E, $49B, $498, $494, $491, $48E,
    $48B, $488, $485, $482, $47E, $47B, $478, $475,
    $472, $46F, $46C, $469, $466, $463, $460, $45D,
    $45A, $457, $454, $451, $44E, $44B, $448, $445,
    $442, $43F, $43C, $439, $436, $433, $430, $42D,
    $42A, $428, $425, $422, $41F, $41C, $419, $416,
    $414, $411, $40E, $40B, $408, $406, $403, $400
    );

  //
  // freq mult table multiplied by 2
  //
  // 1/2, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 10, 12, 12, 15, 15
  //
  mt: Array[0..15] Of UInt8 = (
    1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 20, 24, 24, 30, 30
    );

  //
  // ksl table
  //
  kslrom: Array[0..15] Of UInt8 = (
    0, 32, 40, 45, 48, 51, 53, 55, 56, 58, 59, 60, 61, 62, 63, 64
    );

  kslshift: Array[0..3] Of UInt8 = (
    8, 1, 2, 0
    );

  //
  // envelope generator constants
  //
  eg_incstep: Array[0..3, 0..3] Of UInt8 = (
    (0, 0, 0, 0),
    (1, 0, 0, 0),
    (1, 0, 1, 0),
    (1, 1, 1, 0)
    );

  //
  // address decoding
  //
  ad_slot: Array[0..$1F] Of Int8 = (
    0, 1, 2, 3, 4, 5, -1, -1, 6, 7, 8, 9, 10, 11, -1, -1,
    12, 13, 14, 15, 16, 17, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1
    );

  ch_slot: Array[0..17] Of UInt8 = (
    0, 1, 2, 6, 7, 8, 12, 13, 14, 18, 19, 20, 24, 25, 26, 30, 31, 32
    );

  //
  // Envelope generator
  //

Function OPL3_EnvelopeCalcExp(level: UInt32): Int32; Inline;
Begin
  If (level > $1FFF) Then Begin
    level := $1FFF;
  End;
  result := (exprom[level And $FF] Shl 1) Shr (level Shr 8);
End;

// The 8 waveforms, in C these are the functions OPL3_EnvelopeCalcSin0 .. 7

Function OPL3_EnvelopeCalcSin(waveform: UInt8; phase: UInt16; envelope: UInt16): Int16;
Var
  _out: UInt32;
  neg: Int32;
Begin
  _out := 0;
  neg := 0;
  phase := phase And $3FF;
  Case waveform Of
    0: Begin
        If (phase And $200) <> 0 Then neg := $FFFF;
        If (phase And $100) <> 0 Then
          _out := logsinrom[(phase And $FF) Xor $FF]
        Else
          _out := logsinrom[phase And $FF];
      End;
    1: Begin
        If (phase And $200) <> 0 Then
          _out := $1000
        Else If (phase And $100) <> 0 Then
          _out := logsinrom[(phase And $FF) Xor $FF]
        Else
          _out := logsinrom[phase And $FF];
      End;
    2: Begin
        If (phase And $100) <> 0 Then
          _out := logsinrom[(phase And $FF) Xor $FF]
        Else
          _out := logsinrom[phase And $FF];
      End;
    3: Begin
        If (phase And $100) <> 0 Then
          _out := $1000
        Else
          _out := logsinrom[phase And $FF];
      End;
    4: Begin
        If (phase And $300) = $100 Then neg := $FFFF;
        If (phase And $200) <> 0 Then
          _out := $1000
        Else If (phase And $80) <> 0 Then
          _out := logsinrom[((phase Xor $FF) Shl 1) And $FF]
        Else
          _out := logsinrom[(phase Shl 1) And $FF];
      End;
    5: Begin
        If (phase And $200) <> 0 Then
          _out := $1000
        Else If (phase And $80) <> 0 Then
          _out := logsinrom[((phase Xor $FF) Shl 1) And $FF]
        Else
          _out := logsinrom[(phase Shl 1) And $FF];
      End;
    6: Begin
        If (phase And $200) <> 0 Then neg := $FFFF;
      End;
    7: Begin
        If (phase And $200) <> 0 Then Begin
          neg := $FFFF;
          phase := (phase And $1FF) Xor $1FF;
        End;
        _out := phase Shl 3;
      End;
  End;
  result := Int16(OPL3_EnvelopeCalcExp(_out + (UInt32(envelope) Shl 3)) Xor neg);
End;

Procedure OPL3_EnvelopeUpdateKSL(slot: Popl3_slot);
Var
  ksl: Int32;
Begin
  ksl := (Int32(kslrom[slot^.channel^.f_num Shr 6]) Shl 2)
    - (($08 - Int32(slot^.channel^.block)) * 32);
  If (ksl < 0) Then Begin
    ksl := 0;
  End;
  slot^.eg_ksl := UInt8(ksl);
End;

Procedure OPL3_EnvelopeCalc(slot: Popl3_slot);
Var
  rate, rate_hi, rate_lo, reg_rate, ks, eg_shift, shift: UInt8;
  eg_rout: UInt16;
  eg_inc: Int32;
  nonzero, eg_off, reset: Boolean;
Begin
  reg_rate := 0;
  reset := false;
  slot^.eg_out := Int16(slot^.eg_rout + (slot^.reg_tl Shl 2)
    + (slot^.eg_ksl Shr kslshift[slot^.reg_ksl]) + slot^.trem^);
  If (slot^.key <> 0) And (slot^.eg_gen = envelope_gen_num_release) Then Begin
    reset := true;
    reg_rate := slot^.reg_ar;
  End
  Else Begin
    Case slot^.eg_gen Of
      envelope_gen_num_attack: reg_rate := slot^.reg_ar;
      envelope_gen_num_decay: reg_rate := slot^.reg_dr;
      envelope_gen_num_sustain: Begin
          If (slot^.reg_type = 0) Then Begin
            reg_rate := slot^.reg_rr;
          End;
        End;
      envelope_gen_num_release: reg_rate := slot^.reg_rr;
    End;
  End;
  slot^.pg_reset := ord(reset);
  ks := slot^.channel^.ksv Shr ((slot^.reg_ksr Xor 1) Shl 1);
  nonzero := (reg_rate <> 0);
  rate := ks + (reg_rate Shl 2);
  rate_hi := rate Shr 2;
  rate_lo := rate And $03;
  If (rate_hi And $10) <> 0 Then Begin
    rate_hi := $0F;
  End;
  eg_shift := rate_hi + slot^.chip^.eg_add;
  shift := 0;
  If (nonzero) Then Begin
    If (rate_hi < 12) Then Begin
      If (slot^.chip^.eg_state <> 0) Then Begin
        Case eg_shift Of
          12: shift := 1;
          13: shift := (rate_lo Shr 1) And $01;
          14: shift := rate_lo And $01;
        End;
      End;
    End
    Else Begin
      shift := (rate_hi And $03) + eg_incstep[rate_lo][slot^.chip^.timer And $03];
      If (shift And $04) <> 0 Then Begin
        shift := $03;
      End;
      If (shift = 0) Then Begin
        shift := slot^.chip^.eg_state;
      End;
    End;
  End;
  eg_rout := UInt16(slot^.eg_rout);
  eg_inc := 0;
  eg_off := false;
  // Instant attack
  If (reset) And (rate_hi = $0F) Then Begin
    eg_rout := $00;
  End;
  // Envelope off
  If (slot^.eg_rout And $1F8) = $1F8 Then Begin
    eg_off := true;
  End;
  If (slot^.eg_gen <> envelope_gen_num_attack) And (Not reset) And (eg_off) Then Begin
    eg_rout := $1FF;
  End;
  Case slot^.eg_gen Of
    envelope_gen_num_attack: Begin
        If (slot^.eg_rout = 0) Then Begin
          slot^.eg_gen := envelope_gen_num_decay;
        End
        Else If (slot^.key <> 0) And (shift > 0) And (rate_hi <> $0F) Then Begin
          eg_inc := SarLongint(Int32(Not Int32(slot^.eg_rout)) * (1 Shl shift), 4);
        End;
      End;
    envelope_gen_num_decay: Begin
        If (slot^.eg_rout Shr 4) = slot^.reg_sl Then Begin
          slot^.eg_gen := envelope_gen_num_sustain;
        End
        Else If (Not eg_off) And (Not reset) And (shift > 0) Then Begin
          eg_inc := 1 Shl (shift - 1);
        End;
      End;
    envelope_gen_num_sustain,
      envelope_gen_num_release: Begin
        If (Not eg_off) And (Not reset) And (shift > 0) Then Begin
          eg_inc := 1 Shl (shift - 1);
        End;
      End;
  End;
  slot^.eg_rout := (eg_rout + eg_inc) And $1FF;
  // Key off
  If (reset) Then Begin
    slot^.eg_gen := envelope_gen_num_attack;
  End;
  If (slot^.key = 0) Then Begin
    slot^.eg_gen := envelope_gen_num_release;
  End;
End;

Procedure OPL3_EnvelopeKeyOn(slot: Popl3_slot; _type: UInt8);
Begin
  slot^.key := slot^.key Or _type;
End;

Procedure OPL3_EnvelopeKeyOff(slot: Popl3_slot; _type: UInt8);
Begin
  slot^.key := slot^.key And (Not _type);
End;

//
// Phase Generator
//

Procedure OPL3_PhaseGenerate(slot: Popl3_slot);
Var
  chip: Popl3_chip;
  f_num: UInt16;
  basefreq: UInt32;
  rm_xor, n_bit: UInt8;
  noise: UInt32;
  phase: UInt16;
  range: Int32;
  vibpos: UInt8;
Begin
  chip := slot^.chip;
  f_num := slot^.channel^.f_num;
  If (slot^.reg_vib <> 0) Then Begin
    range := (f_num Shr 7) And 7;
    vibpos := chip^.vibpos;

    If (vibpos And 3) = 0 Then Begin
      range := 0;
    End
    Else If (vibpos And 1) <> 0 Then Begin
      range := range Shr 1;
    End;
    range := range Shr chip^.vibshift;

    If (vibpos And 4) <> 0 Then Begin
      range := -range;
    End;
    f_num := UInt16(f_num + range);
  End;
  basefreq := (UInt32(f_num) Shl slot^.channel^.block) Shr 1;
  phase := UInt16(slot^.pg_phase Shr 9);
  If (slot^.pg_reset <> 0) Then Begin
    slot^.pg_phase := 0;
  End;
  slot^.pg_phase := UInt32(slot^.pg_phase + (UInt32(basefreq * mt[slot^.reg_mult]) Shr 1));
  // Rhythm mode
  noise := chip^.noise;
  slot^.pg_phase_out := phase;
  If (slot^.slot_num = 13) Then Begin // hh
    chip^.rm_hh_bit2 := (phase Shr 2) And 1;
    chip^.rm_hh_bit3 := (phase Shr 3) And 1;
    chip^.rm_hh_bit7 := (phase Shr 7) And 1;
    chip^.rm_hh_bit8 := (phase Shr 8) And 1;
  End;
  If (chip^.rhy And $20) <> 0 Then Begin
    If (slot^.slot_num = 17) Then Begin // tc
      chip^.rm_tc_bit3 := (phase Shr 3) And 1;
      chip^.rm_tc_bit5 := (phase Shr 5) And 1;
    End;
    rm_xor := (chip^.rm_hh_bit2 Xor chip^.rm_hh_bit7)
      Or (chip^.rm_hh_bit3 Xor chip^.rm_tc_bit5)
      Or (chip^.rm_tc_bit3 Xor chip^.rm_tc_bit5);
    Case slot^.slot_num Of
      13: Begin // hh
          slot^.pg_phase_out := rm_xor Shl 9;
          If (rm_xor Xor (noise And 1)) <> 0 Then Begin
            slot^.pg_phase_out := slot^.pg_phase_out Or $D0;
          End
          Else Begin
            slot^.pg_phase_out := slot^.pg_phase_out Or $34;
          End;
        End;
      16: Begin // sd
          slot^.pg_phase_out := (chip^.rm_hh_bit8 Shl 9)
            Or ((chip^.rm_hh_bit8 Xor (noise And 1)) Shl 8);
        End;
      17: Begin // tc
          slot^.pg_phase_out := (rm_xor Shl 9) Or $80;
        End;
    End;
  End;
  n_bit := ((noise Shr 14) Xor noise) And $01;
  chip^.noise := (noise Shr 1) Or (UInt32(n_bit) Shl 22);
End;

//
// Slot
//

Procedure OPL3_SlotWrite20(slot: Popl3_slot; data: UInt8);
Begin
  If ((data Shr 7) And $01) <> 0 Then Begin
    slot^.trem := @slot^.chip^.tremolo;
  End
  Else Begin
    slot^.trem := PByte(@slot^.chip^.zeromod);
  End;
  slot^.reg_vib := (data Shr 6) And $01;
  slot^.reg_type := (data Shr 5) And $01;
  slot^.reg_ksr := (data Shr 4) And $01;
  slot^.reg_mult := data And $0F;
End;

Procedure OPL3_SlotWrite40(slot: Popl3_slot; data: UInt8);
Begin
  slot^.reg_ksl := (data Shr 6) And $03;
  slot^.reg_tl := data And $3F;
  OPL3_EnvelopeUpdateKSL(slot);
End;

Procedure OPL3_SlotWrite60(slot: Popl3_slot; data: UInt8);
Begin
  slot^.reg_ar := (data Shr 4) And $0F;
  slot^.reg_dr := data And $0F;
End;

Procedure OPL3_SlotWrite80(slot: Popl3_slot; data: UInt8);
Begin
  slot^.reg_sl := (data Shr 4) And $0F;
  If (slot^.reg_sl = $0F) Then Begin
    slot^.reg_sl := $1F;
  End;
  slot^.reg_rr := data And $0F;
End;

Procedure OPL3_SlotWriteE0(slot: Popl3_slot; data: UInt8);
Begin
  slot^.reg_wf := data And $07;
  If (slot^.chip^.newm = $00) Then Begin
    slot^.reg_wf := slot^.reg_wf And $03;
  End;
End;

Procedure OPL3_SlotGenerate(slot: Popl3_slot);
Begin
  slot^._out := OPL3_EnvelopeCalcSin(slot^.reg_wf, UInt16(slot^.pg_phase_out + slot^._mod^), UInt16(slot^.eg_out));
End;

Procedure OPL3_SlotCalcFB(slot: Popl3_slot);
Begin
  If (slot^.channel^.fb <> $00) Then Begin
    slot^.fbmod := Int16(SarLongint(slot^.prout + slot^._out, $09 - slot^.channel^.fb));
  End
  Else Begin
    slot^.fbmod := 0;
  End;
  slot^.prout := slot^._out;
End;

//
// Channel
//

Procedure OPL3_ChannelSetOut(channel: Popl3_channel; out0, out1, out2, out3: PInt16);
Begin
  channel^._out[0] := out0;
  channel^._out[1] := out1;
  channel^._out[2] := out2;
  channel^._out[3] := out3;
End;

Procedure OPL3_ChannelSetupAlg(channel: Popl3_channel);
Var
  zero: PInt16;
  s0, s1, p0, p1: Popl3_slot;
Begin
  zero := @channel^.chip^.zeromod;
  s0 := channel^.slots[0];
  s1 := channel^.slots[1];
  If (channel^.chtype = ch_drum) Then Begin
    If (channel^.ch_num = 7) Or (channel^.ch_num = 8) Then Begin
      s0^._mod := zero;
      s1^._mod := zero;
      exit;
    End;
    Case (channel^.alg And $01) Of
      $00: Begin
          s0^._mod := @s0^.fbmod;
          s1^._mod := @s0^._out;
        End;
      $01: Begin
          s0^._mod := @s0^.fbmod;
          s1^._mod := zero;
        End;
    End;
    exit;
  End;
  If (channel^.alg And $08) <> 0 Then Begin
    exit;
  End;
  If (channel^.alg And $04) <> 0 Then Begin
    p0 := channel^.pair^.slots[0];
    p1 := channel^.pair^.slots[1];
    OPL3_ChannelSetOut(channel^.pair, zero, zero, zero, zero);
    Case (channel^.alg And $03) Of
      $00: Begin
          p0^._mod := @p0^.fbmod;
          p1^._mod := @p0^._out;
          s0^._mod := @p1^._out;
          s1^._mod := @s0^._out;
          OPL3_ChannelSetOut(channel, @s1^._out, zero, zero, zero);
        End;
      $01: Begin
          p0^._mod := @p0^.fbmod;
          p1^._mod := @p0^._out;
          s0^._mod := zero;
          s1^._mod := @s0^._out;
          OPL3_ChannelSetOut(channel, @p1^._out, @s1^._out, zero, zero);
        End;
      $02: Begin
          p0^._mod := @p0^.fbmod;
          p1^._mod := zero;
          s0^._mod := @p1^._out;
          s1^._mod := @s0^._out;
          OPL3_ChannelSetOut(channel, @p0^._out, @s1^._out, zero, zero);
        End;
      $03: Begin
          p0^._mod := @p0^.fbmod;
          p1^._mod := zero;
          s0^._mod := @p1^._out;
          s1^._mod := zero;
          OPL3_ChannelSetOut(channel, @p0^._out, @s0^._out, @s1^._out, zero);
        End;
    End;
  End
  Else Begin
    Case (channel^.alg And $01) Of
      $00: Begin
          s0^._mod := @s0^.fbmod;
          s1^._mod := @s0^._out;
          OPL3_ChannelSetOut(channel, @s1^._out, zero, zero, zero);
        End;
      $01: Begin
          s0^._mod := @s0^.fbmod;
          s1^._mod := zero;
          OPL3_ChannelSetOut(channel, @s0^._out, @s1^._out, zero, zero);
        End;
    End;
  End;
End;

Procedure OPL3_ChannelUpdateRhythm(chip: Popl3_chip; data: UInt8);

  Procedure Key(slot: Popl3_slot; bit: UInt8);
  Begin
    If (chip^.rhy And bit) <> 0 Then
      OPL3_EnvelopeKeyOn(slot, egk_drum)
    Else
      OPL3_EnvelopeKeyOff(slot, egk_drum);
  End;

Var
  channel6, channel7, channel8: Popl3_channel;
  chnum: Integer;
Begin
  chip^.rhy := data And $3F;
  If (chip^.rhy And $20) <> 0 Then Begin
    channel6 := @chip^.channel[6];
    channel7 := @chip^.channel[7];
    channel8 := @chip^.channel[8];
    OPL3_ChannelSetOut(channel6, @channel6^.slots[1]^._out, @channel6^.slots[1]^._out, @chip^.zeromod, @chip^.zeromod);
    OPL3_ChannelSetOut(channel7, @channel7^.slots[0]^._out, @channel7^.slots[0]^._out, @channel7^.slots[1]^._out, @channel7^.slots[1]^._out);
    OPL3_ChannelSetOut(channel8, @channel8^.slots[0]^._out, @channel8^.slots[0]^._out, @channel8^.slots[1]^._out, @channel8^.slots[1]^._out);
    For chnum := 6 To 8 Do Begin
      chip^.channel[chnum].chtype := ch_drum;
    End;
    OPL3_ChannelSetupAlg(channel6);
    OPL3_ChannelSetupAlg(channel7);
    OPL3_ChannelSetupAlg(channel8);
    Key(channel7^.slots[0], $01); // hh
    Key(channel8^.slots[1], $02); // tc
    Key(channel8^.slots[0], $04); // tom
    Key(channel7^.slots[1], $08); // sd
    Key(channel6^.slots[0], $10); // bd
    Key(channel6^.slots[1], $10);
  End
  Else Begin
    For chnum := 6 To 8 Do Begin
      chip^.channel[chnum].chtype := ch_2op;
      OPL3_ChannelSetupAlg(@chip^.channel[chnum]);
      OPL3_EnvelopeKeyOff(chip^.channel[chnum].slots[0], egk_drum);
      OPL3_EnvelopeKeyOff(chip^.channel[chnum].slots[1], egk_drum);
    End;
  End;
End;

Procedure OPL3_ChannelWriteA0(channel: Popl3_channel; data: UInt8);
Begin
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op2) Then Begin
    exit;
  End;
  channel^.f_num := (channel^.f_num And $300) Or data;
  channel^.ksv := (channel^.block Shl 1)
    Or ((channel^.f_num Shr ($09 - channel^.chip^.nts)) And $01);
  OPL3_EnvelopeUpdateKSL(channel^.slots[0]);
  OPL3_EnvelopeUpdateKSL(channel^.slots[1]);
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op) Then Begin
    channel^.pair^.f_num := channel^.f_num;
    channel^.pair^.ksv := channel^.ksv;
    OPL3_EnvelopeUpdateKSL(channel^.pair^.slots[0]);
    OPL3_EnvelopeUpdateKSL(channel^.pair^.slots[1]);
  End;
End;

Procedure OPL3_ChannelWriteB0(channel: Popl3_channel; data: UInt8);
Begin
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op2) Then Begin
    exit;
  End;
  channel^.f_num := (channel^.f_num And $FF) Or ((data And $03) Shl 8);
  channel^.block := (data Shr 2) And $07;
  channel^.ksv := (channel^.block Shl 1)
    Or ((channel^.f_num Shr ($09 - channel^.chip^.nts)) And $01);
  OPL3_EnvelopeUpdateKSL(channel^.slots[0]);
  OPL3_EnvelopeUpdateKSL(channel^.slots[1]);
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op) Then Begin
    channel^.pair^.f_num := channel^.f_num;
    channel^.pair^.block := channel^.block;
    channel^.pair^.ksv := channel^.ksv;
    OPL3_EnvelopeUpdateKSL(channel^.pair^.slots[0]);
    OPL3_EnvelopeUpdateKSL(channel^.pair^.slots[1]);
  End;
End;

Procedure OPL3_ChannelWriteC0(channel: Popl3_channel; data: UInt8);
Begin
  channel^.fb := (data And $0E) Shr 1;
  channel^.con := data And $01;
  channel^.alg := channel^.con;
  If (channel^.chip^.newm <> 0) Then Begin
    If (channel^.chtype = ch_4op) Then Begin
      channel^.pair^.alg := $04 Or (channel^.con Shl 1) Or (channel^.pair^.con);
      channel^.alg := $08;
      OPL3_ChannelSetupAlg(channel^.pair);
    End
    Else If (channel^.chtype = ch_4op2) Then Begin
      channel^.alg := $04 Or (channel^.pair^.con Shl 1) Or (channel^.con);
      channel^.pair^.alg := $08;
      OPL3_ChannelSetupAlg(channel);
    End
    Else Begin
      OPL3_ChannelSetupAlg(channel);
    End;
  End
  Else Begin
    OPL3_ChannelSetupAlg(channel);
  End;
  channel^.cha := $FFFF;
  channel^.chb := $FFFF;
  If (channel^.chip^.newm <> 0) Then Begin
    If ((data Shr 4) And $01) = 0 Then channel^.cha := 0;
    If ((data Shr 5) And $01) = 0 Then channel^.chb := 0;
  End;
End;

Procedure OPL3_ChannelKeyOn(channel: Popl3_channel);
Begin
  // The second half of a 4 operator channel is switched by the first half
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op2) Then exit;
  OPL3_EnvelopeKeyOn(channel^.slots[0], egk_norm);
  OPL3_EnvelopeKeyOn(channel^.slots[1], egk_norm);
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op) Then Begin
    OPL3_EnvelopeKeyOn(channel^.pair^.slots[0], egk_norm);
    OPL3_EnvelopeKeyOn(channel^.pair^.slots[1], egk_norm);
  End;
End;

Procedure OPL3_ChannelKeyOff(channel: Popl3_channel);
Begin
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op2) Then exit;
  OPL3_EnvelopeKeyOff(channel^.slots[0], egk_norm);
  OPL3_EnvelopeKeyOff(channel^.slots[1], egk_norm);
  If (channel^.chip^.newm <> 0) And (channel^.chtype = ch_4op) Then Begin
    OPL3_EnvelopeKeyOff(channel^.pair^.slots[0], egk_norm);
    OPL3_EnvelopeKeyOff(channel^.pair^.slots[1], egk_norm);
  End;
End;

Procedure OPL3_ChannelSet4Op(chip: Popl3_chip; data: UInt8);
Var
  bit, chnum: Integer;
Begin
  For bit := 0 To 5 Do Begin
    chnum := bit;
    If (bit >= 3) Then Begin
      chnum := chnum + 9 - 3;
    End;
    If ((data Shr bit) And $01) <> 0 Then Begin
      chip^.channel[chnum].chtype := ch_4op;
      chip^.channel[chnum + 3].chtype := ch_4op2;
    End
    Else Begin
      chip^.channel[chnum].chtype := ch_2op;
      chip^.channel[chnum + 3].chtype := ch_2op;
    End;
  End;
End;

Function OPL3_ClipSample(sample: Int32): Int16;
Begin
  If (sample > 32767) Then Begin
    sample := 32767;
  End
  Else If (sample < -32768) Then Begin
    sample := -32768;
  End;
  result := Int16(sample);
End;

Procedure OPL3_GenerateSlots(chip: Popl3_chip; first, last: Integer);
Var
  ii: Integer;
  slot: Popl3_slot;
Begin
  slot := @chip^.slot[first];
  For ii := first To last Do Begin
    OPL3_SlotCalcFB(slot);
    OPL3_EnvelopeCalc(slot);
    OPL3_PhaseGenerate(slot);
    OPL3_SlotGenerate(slot);
    inc(slot);
  End;
End;

Procedure OPL3_Generate(chip: Popl3_chip; buf: PInt16);
Var
  ii: Integer;
  accm: Int16;
  shift: Integer;
  channel: Popl3_channel;
Begin
  buf[1] := OPL3_ClipSample(chip^.mixbuff[1]);

  OPL3_GenerateSlots(chip, 0, 14);

  chip^.mixbuff[0] := 0;
  channel := @chip^.channel[0];
  For ii := 0 To 17 Do Begin
    accm := Int16(channel^._out[0]^ + channel^._out[1]^ + channel^._out[2]^ + channel^._out[3]^);
    chip^.mixbuff[0] := chip^.mixbuff[0] + Int16(accm And channel^.cha);
    inc(channel);
  End;

  OPL3_GenerateSlots(chip, 15, 17);

  buf[0] := OPL3_ClipSample(chip^.mixbuff[0]);

  OPL3_GenerateSlots(chip, 18, 32);

  chip^.mixbuff[1] := 0;
  channel := @chip^.channel[0];
  For ii := 0 To 17 Do Begin
    accm := Int16(channel^._out[0]^ + channel^._out[1]^ + channel^._out[2]^ + channel^._out[3]^);
    chip^.mixbuff[1] := chip^.mixbuff[1] + Int16(accm And channel^.chb);
    inc(channel);
  End;

  OPL3_GenerateSlots(chip, 33, 35);

  If (chip^.timer And $3F) = $3F Then Begin
    chip^.tremolopos := (chip^.tremolopos + 1) Mod 210;
  End;
  If (chip^.tremolopos < 105) Then Begin
    chip^.tremolo := chip^.tremolopos Shr chip^.tremoloshift;
  End
  Else Begin
    chip^.tremolo := (210 - chip^.tremolopos) Shr chip^.tremoloshift;
  End;

  If (chip^.timer And $3FF) = $3FF Then Begin
    chip^.vibpos := (chip^.vibpos + 1) And 7;
  End;

  chip^.timer := UInt16(chip^.timer + 1);

  chip^.eg_add := 0;
  If (chip^.eg_timer <> 0) Then Begin
    shift := 0;
    While (shift < 36) And (((chip^.eg_timer Shr shift) And 1) = 0) Do Begin
      inc(shift);
    End;
    If (shift > 12) Then Begin
      chip^.eg_add := 0;
    End
    Else Begin
      chip^.eg_add := shift + 1;
    End;
  End;

  If (chip^.eg_timerrem <> 0) Or (chip^.eg_state <> 0) Then Begin
    If (chip^.eg_timer = UInt64($FFFFFFFFF)) Then Begin
      chip^.eg_timer := 0;
      chip^.eg_timerrem := 1;
    End
    Else Begin
      chip^.eg_timer := chip^.eg_timer + 1;
      chip^.eg_timerrem := 0;
    End;
  End;

  chip^.eg_state := chip^.eg_state Xor 1;

  While (chip^.writebuf[chip^.writebuf_cur].time <= chip^.writebuf_samplecnt) Do Begin
    If (chip^.writebuf[chip^.writebuf_cur].reg And $200) = 0 Then Begin
      break;
    End;
    chip^.writebuf[chip^.writebuf_cur].reg := chip^.writebuf[chip^.writebuf_cur].reg And $1FF;
    OPL3_WriteReg(chip, chip^.writebuf[chip^.writebuf_cur].reg,
      chip^.writebuf[chip^.writebuf_cur].data);
    chip^.writebuf_cur := (chip^.writebuf_cur + 1) Mod OPL_WRITEBUF_SIZE;
  End;
  chip^.writebuf_samplecnt := chip^.writebuf_samplecnt + 1;
End;

Procedure OPL3_GenerateResampled(chip: Popl3_chip; buf: PInt16);
Begin
  While (chip^.samplecnt >= chip^.rateratio) Do Begin
    chip^.oldsamples[0] := chip^.samples[0];
    chip^.oldsamples[1] := chip^.samples[1];
    OPL3_Generate(chip, @chip^.samples[0]);
    chip^.samplecnt := chip^.samplecnt - chip^.rateratio;
  End;
  buf[0] := Int16((chip^.oldsamples[0] * (chip^.rateratio - chip^.samplecnt)
    + chip^.samples[0] * chip^.samplecnt) Div chip^.rateratio);
  buf[1] := Int16((chip^.oldsamples[1] * (chip^.rateratio - chip^.samplecnt)
    + chip^.samples[1] * chip^.samplecnt) Div chip^.rateratio);
  chip^.samplecnt := chip^.samplecnt + (1 Shl RSM_FRAC);
End;

Procedure OPL3_Reset(chip: Popl3_chip; samplerate: UInt32);
Var
  slotnum, channum: Integer;
Begin
  FillChar(chip^, sizeof(opl3_chip), 0);
  For slotnum := 0 To 35 Do Begin
    chip^.slot[slotnum].chip := chip;
    chip^.slot[slotnum]._mod := @chip^.zeromod;
    chip^.slot[slotnum].eg_rout := $1FF;
    chip^.slot[slotnum].eg_out := $1FF;
    chip^.slot[slotnum].eg_gen := envelope_gen_num_release;
    chip^.slot[slotnum].trem := PByte(@chip^.zeromod);
    chip^.slot[slotnum].slot_num := slotnum;
  End;
  For channum := 0 To 17 Do Begin
    chip^.channel[channum].slots[0] := @chip^.slot[ch_slot[channum]];
    chip^.channel[channum].slots[1] := @chip^.slot[ch_slot[channum] + 3];
    chip^.slot[ch_slot[channum]].channel := @chip^.channel[channum];
    chip^.slot[ch_slot[channum] + 3].channel := @chip^.channel[channum];
    If (channum Mod 9) < 3 Then Begin
      chip^.channel[channum].pair := @chip^.channel[channum + 3];
    End
    Else If (channum Mod 9) < 6 Then Begin
      chip^.channel[channum].pair := @chip^.channel[channum - 3];
    End;
    chip^.channel[channum].chip := chip;
    OPL3_ChannelSetOut(@chip^.channel[channum], @chip^.zeromod, @chip^.zeromod, @chip^.zeromod, @chip^.zeromod);
    chip^.channel[channum].chtype := ch_2op;
    chip^.channel[channum].cha := $FFFF;
    chip^.channel[channum].chb := $FFFF;
    chip^.channel[channum].ch_num := channum;
    OPL3_ChannelSetupAlg(@chip^.channel[channum]);
  End;
  chip^.noise := 1;
  chip^.rateratio := (samplerate Shl RSM_FRAC) Div 49716;
  chip^.tremoloshift := 4;
  chip^.vibshift := 1;
End;

Procedure OPL3_WriteReg(chip: Popl3_chip; reg: UInt16; v: UInt8);
Var
  high, regm: Integer;
  slot: Popl3_slot;
  channel: Popl3_channel;
Begin
  high := (reg Shr 8) And $01;
  regm := reg And $FF;

  slot := Nil;
  If (ad_slot[regm And $1F] >= 0) Then Begin
    slot := @chip^.slot[18 * high + ad_slot[regm And $1F]];
  End;
  channel := Nil;
  If (regm And $0F) < 9 Then Begin
    channel := @chip^.channel[9 * high + (regm And $0F)];
  End;

  Case (regm And $F0) Of
    $00: Begin
        If (high <> 0) Then Begin
          Case (regm And $0F) Of
            $04: OPL3_ChannelSet4Op(chip, v);
            $05: chip^.newm := v And $01;
          End;
        End
        Else Begin
          Case (regm And $0F) Of
            $08: chip^.nts := (v Shr 6) And $01;
          End;
        End;
      End;
    $20, $30: If assigned(slot) Then OPL3_SlotWrite20(slot, v);
    $40, $50: If assigned(slot) Then OPL3_SlotWrite40(slot, v);
    $60, $70: If assigned(slot) Then OPL3_SlotWrite60(slot, v);
    $80, $90: If assigned(slot) Then OPL3_SlotWrite80(slot, v);
    $E0, $F0: If assigned(slot) Then OPL3_SlotWriteE0(slot, v);
    $A0: If assigned(channel) Then OPL3_ChannelWriteA0(channel, v);
    $B0: Begin
        If (regm = $BD) And (high = 0) Then Begin
          chip^.tremoloshift := (((v Shr 7) Xor 1) Shl 1) + 2;
          chip^.vibshift := ((v Shr 6) And $01) Xor 1;
          OPL3_ChannelUpdateRhythm(chip, v);
        End
        Else If assigned(channel) Then Begin
          OPL3_ChannelWriteB0(channel, v);
          If (v And $20) <> 0 Then Begin
            OPL3_ChannelKeyOn(channel);
          End
          Else Begin
            OPL3_ChannelKeyOff(channel);
          End;
        End;
      End;
    $C0: If assigned(channel) Then OPL3_ChannelWriteC0(channel, v);
  End;
End;

Procedure OPL3_WriteRegBuffered(chip: Popl3_chip; reg: UInt16; v: UInt8);
Var
  time1, time2: UInt64;
Begin
  If (chip^.writebuf[chip^.writebuf_last].reg And $200) <> 0 Then Begin
    OPL3_WriteReg(chip, chip^.writebuf[chip^.writebuf_last].reg And $1FF,
      chip^.writebuf[chip^.writebuf_last].data);

    chip^.writebuf_cur := (chip^.writebuf_last + 1) Mod OPL_WRITEBUF_SIZE;
    chip^.writebuf_samplecnt := chip^.writebuf[chip^.writebuf_last].time;
  End;

  chip^.writebuf[chip^.writebuf_last].reg := reg Or $200;
  chip^.writebuf[chip^.writebuf_last].data := v;
  time1 := chip^.writebuf_lasttime + OPL_WRITEBUF_DELAY;
  time2 := chip^.writebuf_samplecnt;

  If (time1 < time2) Then Begin
    time1 := time2;
  End;

  chip^.writebuf[chip^.writebuf_last].time := time1;
  chip^.writebuf_lasttime := time1;
  chip^.writebuf_last := (chip^.writebuf_last + 1) Mod OPL_WRITEBUF_SIZE;
End;

Procedure OPL3_GenerateStream(chip: Popl3_chip; sndptr: PInt16; numsamples: UInt32);
Begin
  While (numsamples > 0) Do Begin
    OPL3_GenerateResampled(chip, sndptr);
    inc(sndptr, 2);
    dec(numsamples);
  End;
End;

End.
