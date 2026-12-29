Unit i_oplmusic;

{$MODE ObjFPC}{$H+}

(*
 * Port of src/i_oplmusic.c of Crispy Doom: Plays the music like a Sound Blaster
 * with an OPL3 chip. The instruments are taken from the GENMIDI lump.
 *
 * Copyright(C) 1993-1996 Id Software, Inc.
 * Copyright(C) 2005-2014 Simon Howard
 *
 * Not ported: I_OPL_DevMessages (-opldev), DMXOPTION
 *)

// Most of this unit is called in the sound thread, which was not created by FPC
{$R-}{$Q-}{$S-}

Interface

Uses
  ufpc_doom_types, Classes, SysUtils;

Type
  opl_driver_ver_t = (
    opl_doom1_1_666, // Doom 1 v1.666
    opl_doom2_1_666, // Doom 2 v1.666, Hexen, Heretic
    opl_doom_1_9 // Doom v1.9, Strife
    );

Procedure I_SetOPLDriverVer(ver: opl_driver_ver_t);

Function I_OPL_InitMusic(samplerate: int): boolean;
Procedure I_OPL_ShutdownMusic();
Procedure I_OPL_SetMusicVolume(volume: int);
Procedure I_OPL_PauseSong();
Procedure I_OPL_ResumeSong();
Function I_OPL_RegisterSong(data: Pointer; len: int): Pointer;
Procedure I_OPL_UnRegisterSong(handle: Pointer);
Procedure I_OPL_PlaySong(handle: Pointer; looping: boolean);
Procedure I_OPL_StopSong();
Function I_OPL_MusicIsPlaying(): boolean;

Implementation

Uses
  midifile, mus2mid, opl, w_wad;

Const
  GENMIDI_NUM_INSTRS = 128;
  GENMIDI_NUM_PERCUSSION = 47;

  GENMIDI_HEADER = '#OPL_II#';
  GENMIDI_FLAG_FIXED = $0001; (* fixed pitch *)
  GENMIDI_FLAG_2VOICE = $0004; (* double voice (OPL3) *)

Type
  genmidi_op_t = Packed Record
    tremolo: byte;
    attack: byte;
    sustain: byte;
    waveform: byte;
    scale: byte;
    level: byte;
  End;
  Pgenmidi_op_t = ^genmidi_op_t;

  genmidi_voice_t = Packed Record
    modulator: genmidi_op_t;
    feedback: byte;
    carrier: genmidi_op_t;
    unused: byte;
    base_note_offset: short;
  End;
  Pgenmidi_voice_t = ^genmidi_voice_t;

  genmidi_instr_t = Packed Record
    flags: unsigned_short;
    fine_tuning: byte;
    fixed_note: byte;

    voices: Array[0..1] Of genmidi_voice_t;
  End;
  Pgenmidi_instr_t = ^genmidi_instr_t;

  // Data associated with a channel of a track that is currently playing.

  opl_channel_data_t = Record
    // The instrument currently used for this track.
    instrument: Pgenmidi_instr_t;

    // Volume level
    volume: int;
    volume_base: int;

    // Pan
    pan: int;

    // Pitch bend value:
    bend: int;
  End;
  Popl_channel_data_t = ^opl_channel_data_t;

  // Data associated with a track that is currently playing.

  opl_track_data_t = Record
    // Track iterator used to read new events.
    iter: midi_track_iter_t;
  End;
  Popl_track_data_t = ^opl_track_data_t;

  opl_voice_t = Record
    // Index of this voice:
    index: int;

    // The operators used by this voice:
    op1, op2: int;

    // Array used by voice:
    _array: int;

    // Currently-loaded instrument data
    current_instr: Pgenmidi_instr_t;

    // The voice number in the instrument to use.
    // This is normally set to zero; if this is a double voice
    // instrument, it may be one.
    current_instr_voice: int;

    // The channel currently using this voice.
    channel: Popl_channel_data_t;

    // The midi key that this voice is playing.
    key: int;

    // The note being played.  This is normally the same as
    // the key, but if the instrument is a fixed pitch
    // instrument, it is different.
    note: int;

    // The frequency value being used.
    freq: int;

    // The volume of the note being played on this channel.
    note_volume: int;

    // The current volume (register value) that has been set for this channel.
    car_volume: int;
    mod_volume: int;

    // Pan.
    reg_pan: int;

    // Priority.
    priority: int;
  End;
  Popl_voice_t = ^opl_voice_t;

Const
  // Operators used by the different voices.

  voice_operators: Array[0..1, 0..OPL_NUM_VOICES - 1] Of int = (
    ($00, $01, $02, $08, $09, $0A, $10, $11, $12),
    ($03, $04, $05, $0B, $0C, $0D, $13, $14, $15)
    );

  // Frequency values to use for each note.
  //
  // The first 284 values are used for the first seven MIDI note values, the
  // others are the looped range used for all octaves.
  // The last note has an incomplete range, and loops round back to
  // the start.  Note that the last value is actually a buffer overrun
  // and does not fit with the other values.

  frequency_curve: Array[0..667] Of unsigned_short = (
    $133, $133, $134, $134, $135, $136, $136, $137,
    $137, $138, $138, $139, $139, $13A, $13B, $13B,
    $13C, $13C, $13D, $13D, $13E, $13F, $13F, $140,
    $140, $141, $142, $142, $143, $143, $144, $144,
    $145, $146, $146, $147, $147, $148, $149, $149,
    $14A, $14A, $14B, $14C, $14C, $14D, $14D, $14E,
    $14F, $14F, $150, $150, $151, $152, $152, $153,
    $153, $154, $155, $155, $156, $157, $157, $158,
    $158, $159, $15A, $15A, $15B, $15B, $15C, $15D,
    $15D, $15E, $15F, $15F, $160, $161, $161, $162,
    $162, $163, $164, $164, $165, $166, $166, $167,
    $168, $168, $169, $16A, $16A, $16B, $16C, $16C,
    $16D, $16E, $16E, $16F, $170, $170, $171, $172,
    $172, $173, $174, $174, $175, $176, $176, $177,
    $178, $178, $179, $17A, $17A, $17B, $17C, $17C,
    $17D, $17E, $17E, $17F, $180, $181, $181, $182,
    $183, $183, $184, $185, $185, $186, $187, $188,
    $188, $189, $18A, $18A, $18B, $18C, $18D, $18D,
    $18E, $18F, $18F, $190, $191, $192, $192, $193,
    $194, $194, $195, $196, $197, $197, $198, $199,
    $19A, $19A, $19B, $19C, $19D, $19D, $19E, $19F,
    $1A0, $1A0, $1A1, $1A2, $1A3, $1A3, $1A4, $1A5,
    $1A6, $1A6, $1A7, $1A8, $1A9, $1A9, $1AA, $1AB,
    $1AC, $1AD, $1AD, $1AE, $1AF, $1B0, $1B0, $1B1,
    $1B2, $1B3, $1B4, $1B4, $1B5, $1B6, $1B7, $1B8,
    $1B8, $1B9, $1BA, $1BB, $1BC, $1BC, $1BD, $1BE,
    $1BF, $1C0, $1C0, $1C1, $1C2, $1C3, $1C4, $1C4,
    $1C5, $1C6, $1C7, $1C8, $1C9, $1C9, $1CA, $1CB,
    $1CC, $1CD, $1CE, $1CE, $1CF, $1D0, $1D1, $1D2,
    $1D3, $1D3, $1D4, $1D5, $1D6, $1D7, $1D8, $1D8,
    $1D9, $1DA, $1DB, $1DC, $1DD, $1DE, $1DE, $1DF,
    $1E0, $1E1, $1E2, $1E3, $1E4, $1E5, $1E5, $1E6,
    $1E7, $1E8, $1E9, $1EA, $1EB, $1EC, $1ED, $1ED,
    $1EE, $1EF, $1F0, $1F1, $1F2, $1F3, $1F4, $1F5,
    $1F6, $1F6, $1F7, $1F8, $1F9, $1FA, $1FB, $1FC,
    $1FD, $1FE, $1FF, $200, $201, $201, $202, $203,
    $204, $205, $206, $207, $208, $209, $20A, $20B,
    $20C, $20D, $20E, $20F, $210, $210, $211, $212,
    $213, $214, $215, $216, $217, $218, $219, $21A,
    $21B, $21C, $21D, $21E, $21F, $220, $221, $222,
    $223, $224, $225, $226, $227, $228, $229, $22A,
    $22B, $22C, $22D, $22E, $22F, $230, $231, $232,
    $233, $234, $235, $236, $237, $238, $239, $23A,
    $23B, $23C, $23D, $23E, $23F, $240, $241, $242,
    $244, $245, $246, $247, $248, $249, $24A, $24B,
    $24C, $24D, $24E, $24F, $250, $251, $252, $253,
    $254, $256, $257, $258, $259, $25A, $25B, $25C,
    $25D, $25E, $25F, $260, $262, $263, $264, $265,
    $266, $267, $268, $269, $26A, $26C, $26D, $26E,
    $26F, $270, $271, $272, $273, $275, $276, $277,
    $278, $279, $27A, $27B, $27D, $27E, $27F, $280,
    $281, $282, $284, $285, $286, $287, $288, $289,
    $28B, $28C, $28D, $28E, $28F, $290, $292, $293,
    $294, $295, $296, $298, $299, $29A, $29B, $29C,
    $29E, $29F, $2A0, $2A1, $2A2, $2A4, $2A5, $2A6,
    $2A7, $2A9, $2AA, $2AB, $2AC, $2AE, $2AF, $2B0,
    $2B1, $2B2, $2B4, $2B5, $2B6, $2B7, $2B9, $2BA,
    $2BB, $2BD, $2BE, $2BF, $2C0, $2C2, $2C3, $2C4,
    $2C5, $2C7, $2C8, $2C9, $2CB, $2CC, $2CD, $2CE,
    $2D0, $2D1, $2D2, $2D4, $2D5, $2D6, $2D8, $2D9,
    $2DA, $2DC, $2DD, $2DE, $2E0, $2E1, $2E2, $2E4,
    $2E5, $2E6, $2E8, $2E9, $2EA, $2EC, $2ED, $2EE,
    $2F0, $2F1, $2F2, $2F4, $2F5, $2F6, $2F8, $2F9,
    $2FB, $2FC, $2FD, $2FF, $300, $302, $303, $304,
    $306, $307, $309, $30A, $30B, $30D, $30E, $310,
    $311, $312, $314, $315, $317, $318, $31A, $31B,
    $31C, $31E, $31F, $321, $322, $324, $325, $327,
    $328, $329, $32B, $32C, $32E, $32F, $331, $332,
    $334, $335, $337, $338, $33A, $33B, $33D, $33E,
    $340, $341, $343, $344, $346, $347, $349, $34A,
    $34C, $34D, $34F, $350, $352, $353, $355, $357,
    $358, $35A, $35B, $35D, $35E, $360, $361, $363,
    $365, $366, $368, $369, $36B, $36C, $36E, $370,
    $371, $373, $374, $376, $378, $379, $37B, $37C,
    $37E, $380, $381, $383, $384, $386, $388, $389,
    $38B, $38D, $38E, $390, $392, $393, $395, $397,
    $398, $39A, $39C, $39D, $39F, $3A1, $3A2, $3A4,
    $3A6, $3A7, $3A9, $3AB, $3AC, $3AE, $3B0, $3B1,
    $3B3, $3B5, $3B7, $3B8, $3BA, $3BC, $3BD, $3BF,
    $3C1, $3C3, $3C4, $3C6, $3C8, $3CA, $3CB, $3CD,
    $3CF, $3D1, $3D2, $3D4, $3D6, $3D8, $3DA, $3DB,
    $3DD, $3DF, $3E1, $3E3, $3E4, $3E6, $3E8, $3EA,
    $3EC, $3ED, $3EF, $3F1, $3F3, $3F5, $3F6, $3F8,
    $3FA, $3FC, $3FE, $36C
    );

  // Mapping from MIDI volume level to OPL level value.

  volume_mapping_table: Array[0..127] Of int = (
    0, 1, 3, 5, 6, 8, 10, 11,
    13, 14, 16, 17, 19, 20, 22, 23,
    25, 26, 27, 29, 30, 32, 33, 34,
    36, 37, 39, 41, 43, 45, 47, 49,
    50, 52, 54, 55, 57, 59, 60, 61,
    63, 64, 66, 67, 68, 69, 71, 72,
    73, 74, 75, 76, 77, 79, 80, 81,
    82, 83, 84, 84, 85, 86, 87, 88,
    89, 90, 91, 92, 92, 93, 94, 95,
    96, 96, 97, 98, 99, 99, 100, 101,
    101, 102, 103, 103, 104, 105, 105, 106,
    107, 107, 108, 109, 109, 110, 110, 111,
    112, 112, 113, 113, 114, 114, 115, 115,
    116, 117, 117, 118, 118, 119, 119, 120,
    120, 121, 121, 122, 122, 123, 123, 123,
    124, 124, 125, 125, 126, 126, 127, 127
    );

Var
  opl_drv_ver: opl_driver_ver_t = opl_doom_1_9;
  music_initialized: boolean = false;

  start_music_volume: int = 0;
  current_music_volume: int = 0;

  // GENMIDI lump instrument data (main_instrs and percussion_instrs in C):

  instrs: Array[0..GENMIDI_NUM_INSTRS + GENMIDI_NUM_PERCUSSION - 1] Of genmidi_instr_t;

  // Voices:

  voices: Array[0..OPL_NUM_VOICES * 2 - 1] Of opl_voice_t;
  voice_free_list: Array[0..OPL_NUM_VOICES * 2 - 1] Of Popl_voice_t;
  voice_alloced_list: Array[0..OPL_NUM_VOICES * 2 - 1] Of Popl_voice_t;
  voice_free_num: int;
  voice_alloced_num: int;
  opl_opl3mode: boolean;
  num_opl_voices: int;

  // Data for each channel.

  channels: Array[0..MIDI_CHANNELS_PER_TRACK - 1] Of opl_channel_data_t;

  // The song returned by I_OPL_RegisterSong

  registered_song: midi_file_t = Nil;

  // Track data for playing tracks:

  tracks: Array Of opl_track_data_t = Nil;
  num_tracks: int = 0;
  running_tracks: int = 0;
  song_looping: boolean;

  // Tempo control variables

  ticks_per_beat: unsigned_int;
  us_per_beat: unsigned_int;

  // Load instrument table from GENMIDI lump:

Function LoadInstrumentTable(): boolean;
Var
  lump: int;
  data: PByte;
Begin
  result := false;
  lump := W_CheckNumForName('genmidi');
  If (lump < 0) Then exit;
  If (W_LumpLength(lump) < length(GENMIDI_HEADER) + sizeof(instrs)) Then exit;

  // DMX does not check header

  data := W_CacheLumpNum(lump, 0);
  move(data[length(GENMIDI_HEADER)], instrs, sizeof(instrs));
  result := true;
End;

// Get the next available voice from the freelist.

Function GetFreeVoice(): Popl_voice_t;
Var
  i: int;
Begin
  // None available?

  If (voice_free_num = 0) Then Begin
    result := Nil;
    exit;
  End;

  // Remove from free list

  result := voice_free_list[0];

  dec(voice_free_num);

  For i := 0 To voice_free_num - 1 Do Begin
    voice_free_list[i] := voice_free_list[i + 1];
  End;

  // Add to allocated list

  voice_alloced_list[voice_alloced_num] := result;
  inc(voice_alloced_num);
End;

Procedure VoiceKeyOff(voice: Popl_voice_t);
Begin
  OPL_WriteRegister((OPL_REGS_FREQ_2 + voice^.index) Or voice^._array,
    voice^.freq Shr 8);
End;

// Release a voice back to the freelist.

Procedure ReleaseVoice(index: int);
Var
  voice: Popl_voice_t;
  double_voice: boolean;
  i: int;
Begin
  // Doom 2 1.666 OPL crash emulation.
  If (index >= voice_alloced_num) Then Begin
    voice_alloced_num := 0;
    voice_free_num := 0;
    exit;
  End;

  voice := voice_alloced_list[index];

  VoiceKeyOff(voice);

  voice^.channel := Nil;
  voice^.note := 0;

  double_voice := voice^.current_instr_voice <> 0;

  // Remove from alloced list.

  dec(voice_alloced_num);

  For i := index To voice_alloced_num - 1 Do Begin
    voice_alloced_list[i] := voice_alloced_list[i + 1];
  End;

  // Search to the end of the freelist (This is how Doom behaves!)

  voice_free_list[voice_free_num] := voice;
  inc(voice_free_num);

  If (double_voice) And (opl_drv_ver < opl_doom_1_9) Then Begin
    ReleaseVoice(index);
  End;
End;

// Load data to the specified operator

Procedure LoadOperatorData(_operator: int; data: Pgenmidi_op_t;
  max_level: boolean; Out volume: int);
Var
  level: int;
Begin
  // The scale and level fields must be combined for the level register.
  // For the carrier wave we always set the maximum level.

  level := data^.scale;

  If (max_level) Then Begin
    level := level Or $3F;
  End
  Else Begin
    level := level Or data^.level;
  End;

  volume := level;

  OPL_WriteRegister(OPL_REGS_LEVEL + _operator, level);
  OPL_WriteRegister(OPL_REGS_TREMOLO + _operator, data^.tremolo);
  OPL_WriteRegister(OPL_REGS_ATTACK + _operator, data^.attack);
  OPL_WriteRegister(OPL_REGS_SUSTAIN + _operator, data^.sustain);
  OPL_WriteRegister(OPL_REGS_WAVEFORM + _operator, data^.waveform);
End;

// Set the instrument for a particular voice.

Procedure SetVoiceInstrument(voice: Popl_voice_t; instr: Pgenmidi_instr_t; instr_voice: int);
Var
  data: Pgenmidi_voice_t;
  modulating: boolean;
Begin
  // Instrument already set for this channel?

  If (voice^.current_instr = instr) And (voice^.current_instr_voice = instr_voice) Then exit;

  voice^.current_instr := instr;
  voice^.current_instr_voice := instr_voice;

  data := @instr^.voices[instr_voice];

  // Are we usind modulated feedback mode?

  modulating := (data^.feedback And $01) = 0;

  // Doom loads the second operator first, then the first.
  // The carrier is set to minimum volume until the voice volume
  // is set in SetVoiceVolume (below).  If we are not using
  // modulating mode, we must set both to minimum volume.

  LoadOperatorData(voice^.op2 Or voice^._array, @data^.carrier, true, voice^.car_volume);
  LoadOperatorData(voice^.op1 Or voice^._array, @data^.modulator, Not modulating, voice^.mod_volume);

  // Set feedback register that control the connection between the
  // two operators.  Turn on bits in the upper nybble; I think this
  // is for OPL3, where it turns on channel A/B.

  OPL_WriteRegister((OPL_REGS_FEEDBACK + voice^.index) Or voice^._array,
    data^.feedback Or voice^.reg_pan);

  // Calculate voice priority.

  voice^.priority := $0F - (data^.carrier.attack Shr 4)
    + $0F - (data^.carrier.sustain And $0F);
End;

Procedure SetVoiceVolume(voice: Popl_voice_t; volume: int);
Var
  opl_voice: Pgenmidi_voice_t;
  midi_volume, full_volume, car_volume, mod_volume: int;
Begin
  voice^.note_volume := volume;

  opl_voice := @voice^.current_instr^.voices[voice^.current_instr_voice];

  // Multiply note volume and channel volume to get the actual volume.

  midi_volume := 2 * (volume_mapping_table[voice^.channel^.volume] + 1);

  full_volume := (volume_mapping_table[voice^.note_volume] * midi_volume) Shr 9;

  // The volume value to use in the register:
  car_volume := $3F - full_volume;

  // Update the volume register(s) if necessary.

  If (car_volume <> (voice^.car_volume And $3F)) Then Begin
    voice^.car_volume := car_volume Or (voice^.car_volume And $C0);

    OPL_WriteRegister((OPL_REGS_LEVEL + voice^.op2) Or voice^._array, voice^.car_volume);

    // If we are using non-modulated feedback mode, we must set the
    // volume for both voices.

    If ((opl_voice^.feedback And $01) <> 0) And (opl_voice^.modulator.level <> $3F) Then Begin
      mod_volume := opl_voice^.modulator.level;
      If (mod_volume < car_volume) Then Begin
        mod_volume := car_volume;
      End;

      mod_volume := mod_volume Or (voice^.mod_volume And $C0);

      If (mod_volume <> voice^.mod_volume) Then Begin
        voice^.mod_volume := mod_volume;
        OPL_WriteRegister((OPL_REGS_LEVEL + voice^.op1) Or voice^._array,
          mod_volume Or (opl_voice^.modulator.scale And $C0));
      End;
    End;
  End;
End;

Procedure SetVoicePan(voice: Popl_voice_t; pan: int);
Var
  opl_voice: Pgenmidi_voice_t;
Begin
  voice^.reg_pan := pan;
  opl_voice := @voice^.current_instr^.voices[voice^.current_instr_voice];

  OPL_WriteRegister((OPL_REGS_FEEDBACK + voice^.index) Or voice^._array,
    opl_voice^.feedback Or pan);
End;

// Initialize the voice table and freelist

Procedure InitVoices();
Var
  i: int;
Begin
  // Start with an empty free list.

  voice_free_num := num_opl_voices;
  voice_alloced_num := 0;

  // Initialize each voice.

  FillChar(voices, sizeof(voices), 0);
  For i := 0 To num_opl_voices - 1 Do Begin
    voices[i].index := i Mod OPL_NUM_VOICES;
    voices[i].op1 := voice_operators[0][i Mod OPL_NUM_VOICES];
    voices[i].op2 := voice_operators[1][i Mod OPL_NUM_VOICES];
    voices[i]._array := (i Div OPL_NUM_VOICES) Shl 8;
    voices[i].current_instr := Nil;

    // Add this voice to the freelist.

    voice_free_list[i] := @voices[i];
  End;
End;

Procedure SetChannelVolume(channel: Popl_channel_data_t; volume: int; clip_start: boolean);
Var
  i: int;
Begin
  channel^.volume_base := volume;

  If (volume > current_music_volume) Then Begin
    volume := current_music_volume;
  End;

  If (clip_start) And (volume > start_music_volume) Then Begin
    volume := start_music_volume;
  End;

  channel^.volume := volume;

  // Update all voices that this channel is using.

  For i := 0 To num_opl_voices - 1 Do Begin
    If (voices[i].channel = channel) Then Begin
      SetVoiceVolume(@voices[i], voices[i].note_volume);
    End;
  End;
End;

// Set music volume (0 - 127)

Procedure I_OPL_SetMusicVolume(volume: int);
Var
  i: int;
Begin
  If (current_music_volume = volume) Then exit;

  OPL_Lock();

  // Internal state variable.

  current_music_volume := volume;

  // Update the volume of all voices.

  For i := 0 To MIDI_CHANNELS_PER_TRACK - 1 Do Begin
    If (i = 15) Then Begin
      SetChannelVolume(@channels[i], volume, false);
    End
    Else Begin
      SetChannelVolume(@channels[i], channels[i].volume_base, false);
    End;
  End;

  OPL_Unlock();
End;

Function TrackChannelForEvent(event: Pmidi_event_t): Popl_channel_data_t;
Var
  channel_num: int;
Begin
  channel_num := event^.channel;

  // MIDI uses track #9 for percussion, but for MUS it's track #15
  // instead. Because DMX works on MUS data internally, we need to
  // swap back to the MUS version of the channel number.
  If (channel_num = 9) Then Begin
    channel_num := 15;
  End
  Else If (channel_num = 15) Then Begin
    channel_num := 9;
  End;

  result := @channels[channel_num];
End;

Procedure KeyOffEvent(event: Pmidi_event_t);
Var
  channel: Popl_channel_data_t;
  i, key: int;
Begin
  channel := TrackChannelForEvent(event);
  key := event^.param1;

  // Turn off voices being used to play this key.
  // If it is a double voice instrument there will be two.

  i := 0;
  While (i < voice_alloced_num) Do Begin
    If (voice_alloced_list[i]^.channel = channel) And (voice_alloced_list[i]^.key = key) Then Begin
      // Finished with this voice now.

      ReleaseVoice(i);
    End
    Else Begin
      inc(i);
    End;
  End;
End;

// When all voices are in use, we must discard an existing voice to
// play a new note.  Find and free an existing voice.  The channel
// passed to the function is the channel for the new note to be
// played.

Procedure ReplaceExistingVoice();
Var
  i, _result: int;
Begin
  // Check the allocated voices, if we find an instrument that is
  // of a lower priority to the new instrument, discard it.
  // If a voice is being used to play the second voice of an instrument,
  // use that, as second voices are non-essential.
  // Lower numbered MIDI channels implicitly have a higher priority
  // than higher-numbered channels, eg. MIDI channel 1 is never
  // discarded for MIDI channel 2.

  _result := 0;

  For i := 0 To voice_alloced_num - 1 Do Begin
    If (voice_alloced_list[i]^.current_instr_voice <> 0)
      Or (voice_alloced_list[i]^.channel >= voice_alloced_list[_result]^.channel) Then Begin
      _result := i;
    End;
  End;

  ReleaseVoice(_result);
End;

// Alternate versions of ReplaceExistingVoice() used when emulating old
// versions of the DMX library used in Doom 1.666, Heretic and Hexen.

Procedure ReplaceExistingVoiceDoom1();
Var
  i, _result: int;
Begin
  _result := 0;

  For i := 0 To voice_alloced_num - 1 Do Begin
    If (voice_alloced_list[i]^.channel > voice_alloced_list[_result]^.channel) Then Begin
      _result := i;
    End;
  End;

  ReleaseVoice(_result);
End;

Procedure ReplaceExistingVoiceDoom2(channel: Popl_channel_data_t);
Var
  i, _result, priority: int;
Begin
  _result := 0;

  priority := $8000;

  For i := 0 To voice_alloced_num - 3 - 1 Do Begin
    If (voice_alloced_list[i]^.priority < priority)
      And (voice_alloced_list[i]^.channel >= channel) Then Begin
      priority := voice_alloced_list[i]^.priority;
      _result := i;
    End;
  End;

  ReleaseVoice(_result);
End;

// Get the frequency that we should be using for a voice.

Function FrequencyForVoice(voice: Popl_voice_t): int;
Var
  gm_voice: Pgenmidi_voice_t;
  freq_index, octave, sub_index, note: int;
Begin
  note := voice^.note;

  // Apply note offset.
  // Don't apply offset if the instrument is a fixed note instrument.

  gm_voice := @voice^.current_instr^.voices[voice^.current_instr_voice];

  If (LEtoN(voice^.current_instr^.flags) And GENMIDI_FLAG_FIXED) = 0 Then Begin
    note := note + LEtoN(gm_voice^.base_note_offset);
  End;

  // Avoid possible overflow due to base note offset:

  While (note < 0) Do Begin
    note := note + 12;
  End;

  While (note > 95) Do Begin
    note := note - 12;
  End;

  freq_index := 64 + 32 * note + voice^.channel^.bend;

  // If this is the second voice of a double voice instrument, the
  // frequency index can be adjusted by the fine tuning field.

  If (voice^.current_instr_voice <> 0) Then Begin
    freq_index := freq_index + (voice^.current_instr^.fine_tuning Div 2) - 64;
  End;

  If (freq_index < 0) Then Begin
    freq_index := 0;
  End;

  // The first 7 notes use the start of the table, while
  // consecutive notes loop around the latter part.

  If (freq_index < 284) Then Begin
    result := frequency_curve[freq_index];
    exit;
  End;

  sub_index := (freq_index - 284) Mod (12 * 32);
  octave := (freq_index - 284) Div (12 * 32);

  // Once the seventh octave is reached, things break down.
  // We can only go up to octave 7 as a maximum anyway (the OPL
  // register only has three bits for octave number), but for the
  // notes in octave 7, the first five bits have octave=7, the
  // following notes have octave=6.  This 7/6 pattern repeats in
  // following octaves (which are technically impossible to
  // represent anyway).

  If (octave >= 7) Then Begin
    octave := 7;
  End;

  // Calculate the resulting register value to use for the frequency.

  result := frequency_curve[sub_index + 284] Or (octave Shl 10);
End;

// Update the frequency that a voice is programmed to use.

Procedure UpdateVoiceFrequency(voice: Popl_voice_t);
Var
  freq: int;
Begin
  // Calculate the frequency to use for this voice and update it
  // if neccessary.

  freq := FrequencyForVoice(voice);

  If (voice^.freq <> freq) Then Begin
    OPL_WriteRegister((OPL_REGS_FREQ_1 + voice^.index) Or voice^._array, freq And $FF);
    OPL_WriteRegister((OPL_REGS_FREQ_2 + voice^.index) Or voice^._array, (freq Shr 8) Or $20);

    voice^.freq := freq;
  End;
End;

// Program a single voice for an instrument.  For a double voice
// instrument (GENMIDI_FLAG_2VOICE), this is called twice for each
// key on event.

Procedure VoiceKeyOn(channel: Popl_channel_data_t; instrument: Pgenmidi_instr_t;
  instrument_voice, note, key, volume: int);
Var
  voice: Popl_voice_t;
Begin
  If (Not opl_opl3mode) And (opl_drv_ver = opl_doom1_1_666) Then Begin
    instrument_voice := 0;
  End;

  // Find a voice to use for this new note.

  voice := GetFreeVoice();

  If (voice = Nil) Then exit;

  voice^.channel := channel;
  voice^.key := key;

  // Work out the note to use.  This is normally the same as
  // the key, unless it is a fixed pitch instrument.

  If (LEtoN(instrument^.flags) And GENMIDI_FLAG_FIXED) <> 0 Then Begin
    voice^.note := instrument^.fixed_note;
  End
  Else Begin
    voice^.note := note;
  End;

  voice^.reg_pan := channel^.pan;

  // Program the voice with the instrument data:

  SetVoiceInstrument(voice, instrument, instrument_voice);

  // Set the volume level.

  SetVoiceVolume(voice, volume);

  // Write the frequency value to turn the note on.

  voice^.freq := 0;
  UpdateVoiceFrequency(voice);
End;

Procedure KeyOnEvent(event: Pmidi_event_t);
Var
  instrument: Pgenmidi_instr_t;
  channel: Popl_channel_data_t;
  note, key, volume, voicenum: int;
  double_voice: boolean;
Begin
  note := event^.param1;
  key := event^.param1;
  volume := event^.param2;

  // A volume of zero means key off. Some MIDI tracks, eg. the ones
  // in AV.wad, use a second key on with a volume of zero to mean
  // key off.
  If (volume <= 0) Then Begin
    KeyOffEvent(event);
    exit;
  End;

  // The channel.
  channel := TrackChannelForEvent(event);

  // Percussion channel is treated differently.
  If (event^.channel = 9) Then Begin
    If (key < 35) Or (key > 81) Then exit;

    instrument := @instrs[GENMIDI_NUM_INSTRS + key - 35];
    note := 60;
  End
  Else Begin
    instrument := channel^.instrument;
  End;

  double_voice := (LEtoN(instrument^.flags) And GENMIDI_FLAG_2VOICE) <> 0;

  Case opl_drv_ver Of
    opl_doom1_1_666: Begin
        voicenum := ord(double_voice) + 1;
        If (Not opl_opl3mode) Then Begin
          voicenum := 1;
        End;
        While (voice_alloced_num > num_opl_voices - voicenum) Do Begin
          ReplaceExistingVoiceDoom1();
        End;

        // Find and program a voice for this instrument.  If this
        // is a double voice instrument, we must do this twice.

        If (double_voice) Then Begin
          VoiceKeyOn(channel, instrument, 1, note, key, volume);
        End;

        VoiceKeyOn(channel, instrument, 0, note, key, volume);
      End;
    opl_doom2_1_666: Begin
        If (voice_alloced_num = num_opl_voices) Then Begin
          ReplaceExistingVoiceDoom2(channel);
        End;
        If (voice_alloced_num = num_opl_voices - 1) And (double_voice) Then Begin
          ReplaceExistingVoiceDoom2(channel);
        End;

        // Find and program a voice for this instrument.  If this
        // is a double voice instrument, we must do this twice.

        If (double_voice) Then Begin
          VoiceKeyOn(channel, instrument, 1, note, key, volume);
        End;

        VoiceKeyOn(channel, instrument, 0, note, key, volume);
      End;
    opl_doom_1_9: Begin
        If (voice_free_num = 0) Then Begin
          ReplaceExistingVoice();
        End;

        // Find and program a voice for this instrument.  If this
        // is a double voice instrument, we must do this twice.

        VoiceKeyOn(channel, instrument, 0, note, key, volume);

        If (double_voice) Then Begin
          VoiceKeyOn(channel, instrument, 1, note, key, volume);
        End;
      End;
  End;
End;

Procedure ProgramChangeEvent(event: Pmidi_event_t);
Begin
  // Set the instrument used on this channel.

  TrackChannelForEvent(event)^.instrument := @instrs[event^.param1];

  // TODO: Look through existing voices that are turned on on this
  // channel, and change the instrument.
End;

Procedure SetChannelPan(channel: Popl_channel_data_t; pan: int);
Var
  reg_pan, i: int;
Begin
  // The DMX library has the stereo channels backwards, maybe because
  // Paul Radek had a Soundblaster card with the channels reversed, or
  // perhaps it was just a bug in the OPL3 support that was never
  // finished. By default we preserve this bug.

  If (opl_opl3mode) Then Begin
    If (pan >= 96) Then Begin
      reg_pan := $10;
    End
    Else If (pan <= 48) Then Begin
      reg_pan := $20;
    End
    Else Begin
      reg_pan := $30;
    End;
    If (channel^.pan <> reg_pan) Then Begin
      channel^.pan := reg_pan;
      For i := 0 To num_opl_voices - 1 Do Begin
        If (voices[i].channel = channel) Then Begin
          SetVoicePan(@voices[i], reg_pan);
        End;
      End;
    End;
  End;
End;

// Handler for the MIDI_CONTROLLER_ALL_NOTES_OFF channel event.

Procedure AllNotesOff(channel: Popl_channel_data_t);
Var
  i: int;
Begin
  i := 0;
  While (i < voice_alloced_num) Do Begin
    If (voice_alloced_list[i]^.channel = channel) Then Begin
      // Finished with this voice now.

      ReleaseVoice(i);
    End
    Else Begin
      inc(i);
    End;
  End;
End;

Procedure ControllerEvent(event: Pmidi_event_t);
Var
  channel: Popl_channel_data_t;
Begin
  channel := TrackChannelForEvent(event);

  Case event^.param1 Of
    MIDI_CONTROLLER_VOLUME_MSB: SetChannelVolume(channel, event^.param2, true);
    MIDI_CONTROLLER_PAN: SetChannelPan(channel, event^.param2);
    MIDI_CONTROLLER_ALL_NOTES_OFF: AllNotesOff(channel);
  End;
End;

// Process a pitch bend event.

Procedure PitchBendEvent(event: Pmidi_event_t);
Var
  channel: Popl_channel_data_t;
  i: int;
  voice_updated_list: Array[0..OPL_NUM_VOICES * 2 - 1] Of Popl_voice_t;
  voice_updated_num: int;
  voice_not_updated_list: Array[0..OPL_NUM_VOICES * 2 - 1] Of Popl_voice_t;
  voice_not_updated_num: int;
Begin
  voice_updated_num := 0;
  voice_not_updated_num := 0;

  // Update the channel bend value.  Only the MSB of the pitch bend
  // value is considered: this is what Doom does.

  channel := TrackChannelForEvent(event);
  channel^.bend := event^.param2 - 64;

  // Update all voices for this channel.

  For i := 0 To voice_alloced_num - 1 Do Begin
    If (voice_alloced_list[i]^.channel = channel) Then Begin
      UpdateVoiceFrequency(voice_alloced_list[i]);
      voice_updated_list[voice_updated_num] := voice_alloced_list[i];
      inc(voice_updated_num);
    End
    Else Begin
      voice_not_updated_list[voice_not_updated_num] := voice_alloced_list[i];
      inc(voice_not_updated_num);
    End;
  End;

  For i := 0 To voice_not_updated_num - 1 Do Begin
    voice_alloced_list[i] := voice_not_updated_list[i];
  End;

  For i := 0 To voice_updated_num - 1 Do Begin
    voice_alloced_list[i + voice_not_updated_num] := voice_updated_list[i];
  End;
End;

Procedure MetaSetTempo(tempo: unsigned_int);
Begin
  If (tempo = 0) Then exit; // broken file
  OPL_AdjustCallbacks(Single(us_per_beat) / tempo);
  us_per_beat := tempo;
End;

// Process a meta event.

Procedure MetaEvent(event: Pmidi_event_t);
Begin
  // End of track is actually handled when we run out of events
  // in the track, see below. All others can be ignored.

  If (event^.meta_type = MIDI_META_SET_TEMPO) And (length(event^.data) = 3) Then Begin
    MetaSetTempo((event^.data[0] Shl 16) Or (event^.data[1] Shl 8) Or event^.data[2]);
  End;
End;

// Process a MIDI event from a track.

Procedure ProcessEvent(event: Pmidi_event_t);
Begin
  Case event^.event_type Of
    MIDI_EVENT_NOTE_OFF: KeyOffEvent(event);
    MIDI_EVENT_NOTE_ON: KeyOnEvent(event);
    MIDI_EVENT_CONTROLLER: ControllerEvent(event);
    MIDI_EVENT_PROGRAM_CHANGE: ProgramChangeEvent(event);
    MIDI_EVENT_PITCH_BEND: PitchBendEvent(event);
    MIDI_EVENT_META: MetaEvent(event);
    // SysEx events can be ignored.
  End;
End;

// Initialize a channel.

Procedure InitChannel(channel: Popl_channel_data_t);
Begin
  // TODO: Work out sensible defaults?

  channel^.instrument := @instrs[0];
  channel^.volume := current_music_volume;
  channel^.volume_base := 100;
  If (channel^.volume > channel^.volume_base) Then Begin
    channel^.volume := channel^.volume_base;
  End;
  channel^.pan := $30;
  channel^.bend := 0;
End;

Procedure TrackTimerCallback(arg: Pointer); Forward;

Procedure ScheduleTrack(track: Popl_track_data_t);
Var
  nticks: unsigned_int;
  us: uint64_t;
Begin
  // Get the number of microseconds until the next event.

  nticks := MIDI_GetDeltaTime(track^.iter);
  us := (uint64_t(nticks) * us_per_beat) Div ticks_per_beat;

  // Set a timer to be invoked when the next event is
  // ready to play.

  OPL_SetCallback(us, @TrackTimerCallback, track);
End;

// Restart a song from the beginning.

Procedure RestartSong(unused: Pointer);
Var
  i: int;
Begin
  running_tracks := num_tracks;

  start_music_volume := current_music_volume;

  For i := 0 To num_tracks - 1 Do Begin
    MIDI_RestartIterator(tracks[i].iter);
    ScheduleTrack(@tracks[i]);
  End;

  For i := 0 To MIDI_CHANNELS_PER_TRACK - 1 Do Begin
    InitChannel(@channels[i]);
  End;
End;

// Callback function invoked when another event needs to be read from
// a track.

Procedure TrackTimerCallback(arg: Pointer);
Var
  track: Popl_track_data_t;
  event: Pmidi_event_t;
Begin
  track := arg;

  // Get the next event and process it.

  If (Not MIDI_GetNextEvent(track^.iter, event)) Then exit;

  ProcessEvent(event);

  // End of track?

  If (event^.event_type = MIDI_EVENT_META) And (event^.meta_type = MIDI_META_END_OF_TRACK) Then Begin
    dec(running_tracks);

    // When all tracks have finished, restart the song.
    // Don't restart the song immediately, but wait for 5ms
    // before triggering a restart.  Otherwise it is possible
    // to construct an empty MIDI file that causes the game
    // to lock up in an infinite loop. (5ms should be short
    // enough not to be noticeable by the listener).

    If (running_tracks <= 0) And (song_looping) Then Begin
      OPL_SetCallback(5000, @RestartSong, Nil);
    End;

    exit;
  End;

  // Reschedule the callback for the next event in the track.

  ScheduleTrack(track);
End;

// Start playing a mid

Procedure I_OPL_PlaySong(handle: Pointer; looping: boolean);
Var
  _file: midi_file_t;
  i: int;
Begin
  If (Not music_initialized) Or (handle = Nil) Then exit;

  _file := midi_file_t(handle);

  OPL_Lock();

  // Allocate track data.

  num_tracks := MIDI_NumTracks(_file);
  setlength(tracks, num_tracks);
  running_tracks := num_tracks;
  song_looping := looping;

  ticks_per_beat := MIDI_GetFileTimeDivision(_file);

  // Default is 120 bpm.
  // TODO: this is wrong

  us_per_beat := 500 * 1000;

  start_music_volume := current_music_volume;

  For i := 0 To num_tracks - 1 Do Begin
    // Schedule the first event.

    tracks[i].iter := MIDI_IterateTrack(_file, i);
    ScheduleTrack(@tracks[i]);
  End;

  For i := 0 To MIDI_CHANNELS_PER_TRACK - 1 Do Begin
    InitChannel(@channels[i]);
  End;

  // If the music was previously paused, it needs to be unpaused; playing
  // a new song implies that we turn off pause. This matches vanilla
  // behavior of the DMX library, and some of the higher-level code in
  // s_sound.c relies on this.
  OPL_SetPaused(false);

  OPL_Unlock();
End;

Procedure I_OPL_PauseSong();
Var
  i: int;
Begin
  If (Not music_initialized) Then exit;

  OPL_Lock();

  // Pause OPL callbacks.

  OPL_SetPaused(true);

  // Turn off all main instrument voices (not percussion).
  // This is what Vanilla does.

  For i := 0 To num_opl_voices - 1 Do Begin
    If (voices[i].channel <> Nil)
      And (voices[i].current_instr < @instrs[GENMIDI_NUM_INSTRS]) Then Begin
      VoiceKeyOff(@voices[i]);
    End;
  End;

  OPL_Unlock();
End;

Procedure I_OPL_ResumeSong();
Begin
  If (Not music_initialized) Then exit;

  OPL_Lock();
  OPL_SetPaused(false);
  OPL_Unlock();
End;

Procedure I_OPL_StopSong();
Var
  i: int;
Begin
  If (Not music_initialized) Then exit;

  OPL_Lock();

  // Stop all playback.

  OPL_ClearCallbacks();

  // Free all voices.

  For i := 0 To MIDI_CHANNELS_PER_TRACK - 1 Do Begin
    AllNotesOff(@channels[i]);
  End;

  // Free all track data.

  setlength(tracks, 0);
  num_tracks := 0;

  OPL_Unlock();
End;

Procedure I_OPL_UnRegisterSong(handle: Pointer);
Begin
  If (handle = Nil) Then exit;

  If (handle = Pointer(registered_song)) Then Begin
    registered_song := Nil;
  End;
  midi_file_t(handle).free;
End;

Function I_OPL_RegisterSong(data: Pointer; len: int): Pointer;
Var
  stream: TMemoryStream;
  valid: boolean;
Begin
  result := Nil;
  If (Not music_initialized) Then exit;

  stream := TMemoryStream.Create;

  If (len > 4) And CompareMem(data, PChar('MThd'), 4) Then Begin
    stream.WriteBuffer(data^, len);
    valid := true;
  End
  Else Begin
    // Assume a MUS file and try to convert

    valid := ConvertMusToMid(data, len, stream);
  End;

  If (valid) Then Begin
    stream.Position := 0;
    result := MIDI_LoadFile(stream);
  End;

  If (result = Nil) Then Begin
    writeln(stderr, 'I_OPL_RegisterSong: Failed to load MID.');
  End;
  registered_song := midi_file_t(result);

  stream.free;
End;

// Is the song playing?

Function I_OPL_MusicIsPlaying(): boolean;
Begin
  result := (music_initialized) And (num_tracks > 0);
End;

// Shutdown music. The sound output has to be stopped before.

Procedure I_OPL_ShutdownMusic();
Begin
  If (music_initialized) Then Begin
    // Stop currently-playing track, if there is one:

    I_OPL_StopSong();
    FreeAndNil(registered_song);

    music_initialized := false;
  End;
End;

// Initialize music subsystem

Function I_OPL_InitMusic(samplerate: int): boolean;
Begin
  result := false;

  // Load instruments from GENMIDI lump:

  If (Not LoadInstrumentTable()) Then Begin
    writeln(stderr, 'I_OPL_InitMusic: No valid GENMIDI lump, music is disabled.');
    exit;
  End;

  OPL_Init(samplerate);

  opl_opl3mode := true; // [crispy] default to OPL3 emulation
  num_opl_voices := OPL_NUM_VOICES * 2;

  // Initialize all registers.

  OPL_InitRegisters(opl_opl3mode);

  InitVoices();

  num_tracks := 0;
  music_initialized := true;

  result := true;
End;

Procedure I_SetOPLDriverVer(ver: opl_driver_ver_t);
Begin
  opl_drv_ver := ver;
End;

End.
