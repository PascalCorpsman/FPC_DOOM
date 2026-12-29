Unit mus2mid;

{$MODE ObjFPC}{$H+}

(*
 * Port of src/mus2mid.c of Crispy Doom
 *
 * Copyright(C) 1993-1996 Id Software, Inc.
 * Copyright(C) 2005-2014 Simon Howard
 * Copyright(C) 2006 Ben Ryves 2006
 *)

Interface

Uses
  ufpc_doom_types, Classes, SysUtils;

// Read a MUS file from memory and append a MIDI file to a stream.
//
// Returns true on success (attention: in C true means failure).

Function ConvertMusToMid(musdata: PByte; len: int; midioutput: TStream): boolean;

Implementation

Const
  NUM_CHANNELS = 16;

  MIDI_PERCUSSION_CHAN = 9;
  MUS_PERCUSSION_CHAN = 15;

  // MUS event codes
  mus_releasekey = $00;
  mus_presskey = $10;
  mus_pitchwheel = $20;
  mus_systemevent = $30;
  mus_changecontroller = $40;
  mus_scoreend = $60;

  // MIDI event codes
  midi_releasekey = $80;
  midi_presskey = $90;
  midi_changecontroller = $B0;
  midi_changepatch = $C0;
  midi_pitchwheel = $E0;

  // Standard MIDI type 0 header + track header
  midiheader: Array[0..21] Of byte = (
    ord('M'), ord('T'), ord('h'), ord('d'), // Main header
    $00, $00, $00, $06, // Header size
    $00, $00, // MIDI type (0)
    $00, $01, // Number of tracks
    $00, $46, // Resolution
    ord('M'), ord('T'), ord('r'), ord('k'), // Start of track
    $00, $00, $00, $00 // Placeholder for track length
    );

  controller_map: Array[0..14] Of byte = (
    $00, $20, $01, $07, $0A, $0B, $5B, $5D,
    $40, $43, $78, $7B, $7E, $7F, $79
    );

Type
  // Structure to hold MUS file header
  musheader = Packed Record
    id: Array[0..3] Of char;
    scorelength: unsigned_short;
    scorestart: unsigned_short;
    primarychannels: unsigned_short;
    secondarychannels: unsigned_short;
    instrumentcount: unsigned_short;
  End;

Var
  // Cached channel velocities
  channelvelocities: Array[0..NUM_CHANNELS - 1] Of byte = (
    127, 127, 127, 127, 127, 127, 127, 127,
    127, 127, 127, 127, 127, 127, 127, 127
    );

  // Timestamps between sequences of MUS events
  queuedtime: unsigned_int = 0;

  // Counter for the length of the track
  tracksize: unsigned_int;

  channel_map: Array[0..NUM_CHANNELS - 1] Of int;

  // Write timestamp to a MIDI file.

Procedure WriteTime(time: unsigned_int; midioutput: TStream);
Var
  buffer: UInt64; // in C 32 bit, which is not enough for a time >= 2^28
Begin
  buffer := time And $7F;
  time := time Shr 7;
  While (time <> 0) Do Begin
    buffer := buffer Shl 8;
    buffer := buffer Or ((time And $7F) Or $80);
    time := time Shr 7;
  End;

  While true Do Begin
    midioutput.WriteByte(buffer And $FF);
    inc(tracksize);
    If (buffer And $80) <> 0 Then Begin
      buffer := buffer Shr 8;
    End
    Else Begin
      queuedtime := 0;
      exit;
    End;
  End;
End;

// Write the end of track marker

Procedure WriteEndTrack(midioutput: TStream);
Begin
  WriteTime(queuedtime, midioutput);
  midioutput.WriteByte($FF);
  midioutput.WriteByte($2F);
  midioutput.WriteByte($00);
  inc(tracksize, 3);
End;

// Write a key press event

Procedure WritePressKey(channel, key, velocity: byte; midioutput: TStream);
Begin
  WriteTime(queuedtime, midioutput);
  midioutput.WriteByte(midi_presskey Or channel);
  midioutput.WriteByte(key And $7F);
  midioutput.WriteByte(velocity And $7F);
  inc(tracksize, 3);
End;

// Write a key release event

Procedure WriteReleaseKey(channel, key: byte; midioutput: TStream);
Begin
  WriteTime(queuedtime, midioutput);
  midioutput.WriteByte(midi_releasekey Or channel);
  midioutput.WriteByte(key And $7F);
  midioutput.WriteByte(0);
  inc(tracksize, 3);
End;

// Write a pitch wheel/bend event

Procedure WritePitchWheel(channel: byte; wheel: int; midioutput: TStream);
Begin
  WriteTime(queuedtime, midioutput);
  midioutput.WriteByte(midi_pitchwheel Or channel);
  midioutput.WriteByte(wheel And $7F);
  midioutput.WriteByte((wheel Shr 7) And $7F);
  inc(tracksize, 3);
End;

// Write a patch change event

Procedure WriteChangePatch(channel, patch: byte; midioutput: TStream);
Begin
  WriteTime(queuedtime, midioutput);
  midioutput.WriteByte(midi_changepatch Or channel);
  midioutput.WriteByte(patch And $7F);
  inc(tracksize, 2);
End;

// Write a valued controller change event

Procedure WriteChangeController_Valued(channel, control, value: byte; midioutput: TStream);
Begin
  WriteTime(queuedtime, midioutput);
  midioutput.WriteByte(midi_changecontroller Or channel);
  midioutput.WriteByte(control And $7F);

  // Quirk in vanilla DOOM? MUS controller values should be
  // 7-bit, not 8-bit.
  // Fix on said quirk to stop MIDI players from complaining that
  // the value is out of range:
  If (value And $80) <> 0 Then Begin
    value := $7F;
  End;
  midioutput.WriteByte(value);
  inc(tracksize, 3);
End;

// Write a valueless controller change event

Procedure WriteChangeController_Valueless(channel, control: byte; midioutput: TStream);
Begin
  WriteChangeController_Valued(channel, control, 0, midioutput);
End;

// Allocate a free MIDI channel.

Function AllocateMIDIChannel(): int;
Var
  max, i: int;
Begin
  // Find the current highest-allocated channel.

  max := -1;

  For i := 0 To NUM_CHANNELS - 1 Do Begin
    If (channel_map[i] > max) Then Begin
      max := channel_map[i];
    End;
  End;

  // max is now equal to the highest-allocated MIDI channel.  We can
  // now allocate the next available channel.  This also works if
  // no channels are currently allocated (max=-1)

  result := max + 1;

  // Don't allocate the MIDI percussion channel!

  If (result = MIDI_PERCUSSION_CHAN) Then Begin
    inc(result);
  End;
End;

// Given a MUS channel number, get the MIDI channel number to use
// in the outputted file.

Function GetMIDIChannel(mus_channel: int; midioutput: TStream): int;
Begin
  // Find the MIDI channel to use for this MUS channel.
  // MUS channel 15 is the percusssion channel.

  If (mus_channel = MUS_PERCUSSION_CHAN) Then Begin
    result := MIDI_PERCUSSION_CHAN;
  End
  Else Begin
    // If a MIDI channel hasn't been allocated for this MUS channel
    // yet, allocate the next free MIDI channel.

    If (channel_map[mus_channel] = -1) Then Begin
      channel_map[mus_channel] := AllocateMIDIChannel();

      // First time using the channel, send an "all notes off"
      // event. This fixes "The D_DDTBLU disease" described here:
      // https://www.doomworld.com/vb/source-ports/66802-the
      WriteChangeController_Valueless(channel_map[mus_channel], $7B, midioutput);
    End;

    result := channel_map[mus_channel];
  End;
End;

Function ConvertMusToMid(musdata: PByte; len: int; midioutput: TStream): boolean;
Var
  readpos: int;

  Function ReadByte(Out value: byte): Boolean;
  Begin
    value := 0;
    result := readpos < len;
    If (Not result) Then exit;
    value := musdata[readpos];
    inc(readpos);
  End;

Var
  // Header for the MUS file
  musfileheader: musheader;

  // Descriptor for the current MUS event
  eventdescriptor: byte;
  channel: int; // Channel number

  // Bunch of vars read from MUS lump
  key: byte;
  controllernumber: byte;
  controllervalue: byte;

  // Flag for when the score end marker is hit.
  hitscoreend: Boolean;

  // Temp working byte
  working: byte;
  // Used in building up time delays
  timedelay: unsigned_int;

  headerpos: int64;
Begin
  result := false;
  hitscoreend := false;
  queuedtime := 0;

  // Initialise channel map to mark all channels as unused.

  For channel := 0 To NUM_CHANNELS - 1 Do Begin
    channel_map[channel] := -1;
  End;

  // Grab the header

  If (len < sizeof(musfileheader)) Then exit;
  move(musdata^, musfileheader, sizeof(musfileheader));

  // Check MUS header
  If (musfileheader.id <> 'MUS'#$1A) Then exit;

  // Seek to where the data is held
  readpos := LEtoN(musfileheader.scorestart);

  // So, we can assume the MUS file is faintly legit. Let's start
  // writing MIDI data...

  headerpos := midioutput.Position;
  midioutput.WriteBuffer(midiheader, sizeof(midiheader));
  tracksize := 0;

  // Now, process the MUS file:
  While (Not hitscoreend) Do Begin
    // Handle a block of events:

    While (Not hitscoreend) Do Begin
      // Fetch channel number and event code:

      If (Not ReadByte(eventdescriptor)) Then exit;

      channel := GetMIDIChannel(eventdescriptor And $0F, midioutput);

      Case (eventdescriptor And $70) Of
        mus_releasekey: Begin
            If (Not ReadByte(key)) Then exit;
            WriteReleaseKey(channel, key, midioutput);
          End;

        mus_presskey: Begin
            If (Not ReadByte(key)) Then exit;
            If (key And $80) <> 0 Then Begin
              If (Not ReadByte(working)) Then exit;
              channelvelocities[channel] := working And $7F;
            End;
            WritePressKey(channel, key, channelvelocities[channel], midioutput);
          End;

        mus_pitchwheel: Begin
            If (Not ReadByte(key)) Then exit;
            WritePitchWheel(channel, key * 64, midioutput);
          End;

        mus_systemevent: Begin
            If (Not ReadByte(controllernumber)) Then exit;
            If (controllernumber < 10) Or (controllernumber > 14) Then exit;
            WriteChangeController_Valueless(channel, controller_map[controllernumber], midioutput);
          End;

        mus_changecontroller: Begin
            If (Not ReadByte(controllernumber)) Then exit;
            If (Not ReadByte(controllervalue)) Then exit;
            If (controllernumber = 0) Then Begin
              WriteChangePatch(channel, controllervalue, midioutput);
            End
            Else Begin
              If (controllernumber > 9) Then exit;
              WriteChangeController_Valued(channel, controller_map[controllernumber],
                controllervalue, midioutput);
            End;
          End;

        mus_scoreend: hitscoreend := true;
      Else Begin
          exit;
        End;
      End;

      If (eventdescriptor And $80) <> 0 Then break;
    End;

    // Now we need to read the time code:
    If (Not hitscoreend) Then Begin
      timedelay := 0;
      Repeat
        If (Not ReadByte(working)) Then exit;
        timedelay := unsigned_int((UInt64(timedelay) * 128 + (working And $7F)) And $FFFFFFFF);
      Until (working And $80) = 0;
      queuedtime := unsigned_int((UInt64(queuedtime) + timedelay) And $FFFFFFFF);
    End;
  End;

  // End of track
  WriteEndTrack(midioutput);

  // Write the track size into the stream
  midioutput.Position := headerpos + 18;
  midioutput.WriteDWord(NtoBE(DWord(tracksize)));
  midioutput.Position := midioutput.Size;

  result := true;
End;

End.
