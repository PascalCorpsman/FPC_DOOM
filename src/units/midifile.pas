Unit midifile;

{$MODE ObjFPC}{$H+}

(*
 * Port of src/midifile.c of Crispy Doom: Reading of MIDI files.
 *
 * Copyright(C) 2005-2014 Simon Howard
 *)

// MIDI_GetNextEvent and MIDI_GetDeltaTime are called in the sound thread
{$S-}

Interface

Uses
  ufpc_doom_types, Classes, SysUtils;

Const
  MIDI_CHANNELS_PER_TRACK = 16;

  // midi_event_type_t
  MIDI_EVENT_NOTE_OFF = $80;
  MIDI_EVENT_NOTE_ON = $90;
  MIDI_EVENT_AFTERTOUCH = $A0;
  MIDI_EVENT_CONTROLLER = $B0;
  MIDI_EVENT_PROGRAM_CHANGE = $C0;
  MIDI_EVENT_CHAN_AFTERTOUCH = $D0;
  MIDI_EVENT_PITCH_BEND = $E0;

  MIDI_EVENT_SYSEX = $F0;
  MIDI_EVENT_SYSEX_SPLIT = $F7;
  MIDI_EVENT_META = $FF;

  // midi_controller_t (only the used ones)
  MIDI_CONTROLLER_VOLUME_MSB = $07;
  MIDI_CONTROLLER_PAN = $0A;
  MIDI_CONTROLLER_ALL_NOTES_OFF = $7B;

  // midi_meta_event_type_t (only the used ones)
  MIDI_META_END_OF_TRACK = $2F;
  MIDI_META_SET_TEMPO = $51;

Type
  Pmidi_event_t = ^midi_event_t;

  midi_event_t = Record
    // Time between the previous event and this event.
    delta_time: unsigned_int;

    // Type of event:
    event_type: byte;

    // Channel events: The channel number to which this applies
    channel: byte;
    // Extra parameters:
    param1: byte;
    param2: byte;

    // Meta events:
    meta_type: byte;
    // Meta and SysEx event data:
    data: Array Of byte;
  End;

  Pmidi_track_t = ^midi_track_t;

  midi_track_t = Record
    // Events in this track:
    events: Array Of midi_event_t;
    num_events: int;
  End;

  Pmidi_track_iter_t = ^midi_track_iter_t;

  midi_track_iter_t = Record
    track: Pmidi_track_t;
    position: int;
  End;

  { midi_file_t }

  midi_file_t = Class
    time_division: short;
    // All tracks in this file:
    tracks: Array Of midi_track_t;
  End;

  // Load a MIDI file, result = Nil on error. Free it with .free
Function MIDI_LoadFile(stream: TStream): midi_file_t;

// Get the time division value from the MIDI header.
Function MIDI_GetFileTimeDivision(_file: midi_file_t): unsigned_int;

// Get the number of tracks in a MIDI file.
Function MIDI_NumTracks(_file: midi_file_t): int;

// Start iterating over the events in a track.
Function MIDI_IterateTrack(_file: midi_file_t; track_num: int): midi_track_iter_t;

// Get the time until the next MIDI event in a track.
Function MIDI_GetDeltaTime(Const iter: midi_track_iter_t): unsigned_int;

// Get a pointer to the next MIDI event.
Function MIDI_GetNextEvent(Var iter: midi_track_iter_t; Out event: Pmidi_event_t): boolean;

// Reset an iterator to the beginning of a track.
Procedure MIDI_RestartIterator(Var iter: midi_track_iter_t);

Implementation

Const
  HEADER_CHUNK_ID = 'MThd';
  TRACK_CHUNK_ID = 'MTrk';

Type
  chunk_id_t = Array[0..3] Of char;

  // Raised by everything below, caught in MIDI_LoadFile

  EMidiError = Class(Exception);

  // Check the header of a chunk, returns its size

Function ReadChunkHeader(stream: TStream; Const expected_id: String): unsigned_int;
Var
  id: chunk_id_t;
Begin
  id := '    ';
  stream.ReadBuffer(id, sizeof(id));
  If (id <> expected_id) Then Begin
    Raise EMidiError.CreateFmt('Expected "%s" chunk header', [expected_id]);
  End;
  result := BEtoN(stream.ReadDWord);
End;

// Read a variable-length value.

Function ReadVariableLength(stream: TStream): unsigned_int;
Var
  i: int;
  b: byte;
Begin
  result := 0;

  For i := 0 To 3 Do Begin
    b := stream.ReadByte;

    // Insert the bottom seven bits from this byte.

    result := (result Shl 7) Or (b And $7F);

    // If the top bit is not set, this is the end.

    If (b And $80) = 0 Then exit;
  End;

  Raise EMidiError.Create('Variable-length value too long: maximum of four bytes');
End;

// Read the length and the data of a SysEx or meta event

Procedure ReadByteSequence(Var event: midi_event_t; stream: TStream);
Var
  num_bytes: unsigned_int;
Begin
  num_bytes := ReadVariableLength(stream);
  If (num_bytes > stream.Size - stream.Position) Then Begin
    Raise EMidiError.Create('Unexpected end of file');
  End;
  setlength(event.data, num_bytes);
  If (num_bytes > 0) Then Begin
    stream.ReadBuffer(event.data[0], num_bytes);
  End;
End;

Procedure ReadEvent(Var event: midi_event_t; Var last_event_type: byte; stream: TStream);
Var
  event_type: byte;
Begin
  event.delta_time := ReadVariableLength(stream);
  event_type := stream.ReadByte;

  // All event types have their top bit set.  Therefore, if
  // the top bit is not set, it is because we are using the "same
  // as previous event type" shortcut to save a byte.  Skip back
  // a byte so that we read this byte again.

  If (event_type And $80) = 0 Then Begin
    event_type := last_event_type;
    stream.Seek(-1, soCurrent);
  End
  Else Begin
    last_event_type := event_type;
  End;

  // Check event type:

  Case (event_type And $F0) Of
    MIDI_EVENT_NOTE_OFF,
      MIDI_EVENT_NOTE_ON,
      MIDI_EVENT_AFTERTOUCH,
      MIDI_EVENT_CONTROLLER,
      MIDI_EVENT_PITCH_BEND,
      MIDI_EVENT_PROGRAM_CHANGE,
      MIDI_EVENT_CHAN_AFTERTOUCH: Begin
        event.event_type := event_type And $F0;
        event.channel := event_type And $0F;
        // The parameters are used as an index into tables -> do not trust the file, they have only 7 bit
        event.param1 := stream.ReadByte And $7F;
        If (event.event_type <> MIDI_EVENT_PROGRAM_CHANGE) And (event.event_type <> MIDI_EVENT_CHAN_AFTERTOUCH) Then Begin
          event.param2 := stream.ReadByte And $7F;
        End;
        exit;
      End;
  End;

  // Specific value?

  event.event_type := event_type;
  Case event_type Of
    MIDI_EVENT_SYSEX,
      MIDI_EVENT_SYSEX_SPLIT: Begin
        ReadByteSequence(event, stream);
      End;
    MIDI_EVENT_META: Begin
        event.meta_type := stream.ReadByte;
        ReadByteSequence(event, stream);
      End;
  Else Begin
      Raise EMidiError.CreateFmt('Unknown MIDI event type: 0x%x', [event_type]);
    End;
  End;
End;

Procedure ReadTrack(Var track: midi_track_t; stream: TStream);
Var
  last_event_type: byte;
  event: Pmidi_event_t;
Begin
  track.num_events := 0;
  track.events := Nil;

  // Read the header:

  ReadChunkHeader(stream, TRACK_CHUNK_ID);

  // Then the events:

  last_event_type := 0;

  Repeat
    If (track.num_events >= length(track.events)) Then Begin
      setlength(track.events, length(track.events) * 2 + 1024);
    End;
    event := @track.events[track.num_events];
    ReadEvent(event^, last_event_type, stream);
    inc(track.num_events);
  Until (event^.event_type = MIDI_EVENT_META) And (event^.meta_type = MIDI_META_END_OF_TRACK);
End;

// Read and check the header chunk.

Procedure ReadFileHeader(_file: midi_file_t; stream: TStream);
Var
  format_type, num_tracks: unsigned_short;
Begin
  If (ReadChunkHeader(stream, HEADER_CHUNK_ID) <> 6) Then Begin
    Raise EMidiError.Create('Invalid MIDI chunk header!');
  End;
  format_type := BEtoN(stream.ReadWord);
  num_tracks := BEtoN(stream.ReadWord);
  _file.time_division := short(BEtoN(stream.ReadWord));

  If ((format_type <> 0) And (format_type <> 1)) Or (num_tracks < 1) Then Begin
    Raise EMidiError.Create('Only type 0/1 MIDI files supported!');
  End;
  If (MIDI_GetFileTimeDivision(_file) = 0) Then Begin
    Raise EMidiError.Create('Invalid time division');
  End;
  setlength(_file.tracks, num_tracks);
End;

Function MIDI_LoadFile(stream: TStream): midi_file_t;
Var
  i: int;
Begin
  result := midi_file_t.Create;
  Try
    ReadFileHeader(result, stream);
    For i := 0 To high(result.tracks) Do Begin
      ReadTrack(result.tracks[i], stream);
    End;
  Except
    On e: Exception Do Begin
      writeln(stderr, 'MIDI_LoadFile: ' + e.Message);
      FreeAndNil(result);
    End;
  End;
End;

Function MIDI_NumTracks(_file: midi_file_t): int;
Begin
  result := length(_file.tracks);
End;

Function MIDI_IterateTrack(_file: midi_file_t; track_num: int): midi_track_iter_t;
Begin
  result.track := @_file.tracks[track_num];
  result.position := 0;
End;

Function MIDI_GetDeltaTime(Const iter: midi_track_iter_t): unsigned_int;
Begin
  If (iter.position < iter.track^.num_events) Then Begin
    result := iter.track^.events[iter.position].delta_time;
  End
  Else Begin
    result := 0;
  End;
End;

Function MIDI_GetNextEvent(Var iter: midi_track_iter_t; Out event: Pmidi_event_t): boolean;
Begin
  event := Nil;
  result := iter.position < iter.track^.num_events;
  If (result) Then Begin
    event := @iter.track^.events[iter.position];
    inc(iter.position);
  End;
End;

Function MIDI_GetFileTimeDivision(_file: midi_file_t): unsigned_int;
Begin
  // Negative time division indicates SMPTE time and must be handled
  // differently.
  If (_file.time_division < 0) Then Begin
    result := -(_file.time_division Div 256) * (_file.time_division And $FF);
  End
  Else Begin
    result := _file.time_division;
  End;
End;

Procedure MIDI_RestartIterator(Var iter: midi_track_iter_t);
Begin
  iter.position := 0;
End;

End.
