Unit opl_bass;

{$MODE ObjFPC}{$H+}

(*
 * Sound output for the OPL emulator, replaces the SDL part of opl/opl_sdl.c
 *)

// The stream function is called in a thread that was not created by FPC
{$R-}{$Q-}{$S-}

Interface

// BASS has to be initialized already
Function OPL_BASS_Init(samplerate: Integer): Boolean;
Procedure OPL_BASS_Shutdown();

Implementation

Uses
  bass, opl;

Const
  // Length of the buffer in ms: this is also the delay until a new song, a new
  // volume or the pause can be heard.
  BUFFER_LENGTH = 200;

Var
  stream: HSTREAM = 0;

Function OPL_Mix_Callback(handle: HSTREAM; buffer: Pointer; length: DWORD; user: Pointer): DWORD; {$IFDEF Windows} stdcall{$ELSE} cdecl{$ENDIF};
Begin
  OPL_FillBuffer(buffer, length Div 4); // 16 Bit * 2 channels
  result := length And (Not DWORD(3));
End;

// While the channel is locked, BASS does not call OPL_Mix_Callback

Procedure LockStream(lock: Boolean);
Begin
  BASS_ChannelLock(stream, lock);
End;

Function OPL_BASS_Init(samplerate: Integer): Boolean;
Var
  oldBuffer: DWORD;
Begin
  OPL_BASS_Shutdown();
  oldBuffer := BASS_GetConfig(BASS_CONFIG_BUFFER);
  BASS_SetConfig(BASS_CONFIG_BUFFER, BUFFER_LENGTH);
  stream := BASS_StreamCreate(samplerate, 2, 0, @OPL_Mix_Callback, Nil);
  BASS_SetConfig(BASS_CONFIG_BUFFER, oldBuffer);
  result := stream <> 0;
  If (Not result) Then exit;
  OPL_SetLockFunc(@LockStream);
  result := BASS_ChannelPlay(stream, false);
  If (Not result) Then Begin
    OPL_BASS_Shutdown();
  End;
End;

Procedure OPL_BASS_Shutdown();
Begin
  If (stream = 0) Then exit;
  OPL_SetLockFunc(Nil);
  BASS_StreamFree(stream);
  stream := 0;
End;

End.
