Unit i_sound;

{$MODE ObjFPC}{$H+}

Interface

Uses
  ufpc_doom_types, Classes, SysUtils
  , sounds
  , d_mode
  ;

Const
  // so that the individual game logic and sound driver code agree
  NORM_PITCH = 127;


Procedure I_InitSound(mission: GameMission_t);
Procedure I_ShutdownSound();
Function I_GetSfxLumpNum(sfxinfo: Psfxinfo_t): int;
//Procedure I_UpdateSound();
//Procedure I_UpdateSoundParams(channel: int; vol: int; sep: int);
Function I_StartSound(sfxinfo: Psfxinfo_t; channel: int; vol: int; sep: int; pitch: int): int;
//Procedure I_StopSound(channel: int);
//Function I_SoundIsPlaying(channel: int): boolean;
//Procedure I_PrecacheSounds(Var sounds: sfxinfo_t; num_sounds: int);


Procedure I_InitMusic();
Procedure I_ShutdownMusic();
Procedure I_SetMusicVolume(volume: int);
Procedure I_PauseSong();
Procedure I_ResumeSong();
Function I_RegisterSong(data: Pointer; len: int): Pointer;
Procedure I_UnRegisterSong(handle: Pointer);
Procedure I_PlaySong(handle: Pointer; looping: boolean);
Procedure I_StopSong();
Function I_MusicIsPlaying(): boolean;

Implementation

Uses
  i_sdlsound, i_oplmusic, opl_bass
  , m_argv
  ;

Const
  snd_samplerate = 44100;

// Find and initialize a sound_module_t appropriate for the setting
// in snd_sfxdevice.

Function InitSfxModule(mission: GameMission_t): boolean;
Begin
  result := I_SDL_InitSound(mission); // TODO: das hier ist alles noch hacky ..
  //    int i;
  //
  //    sound_module = NULL;
  //
  //    for (i=0; sound_modules[i] != NULL; ++i)
  //    {
  //        // Is the sfx device in the list of devices supported by
  //        // this module?
  //
  //        if (SndDeviceInList(snd_sfxdevice,
  //                            sound_modules[i]->sound_devices,
  //                            sound_modules[i]->num_sound_devices))
  //        {
  //            // Initialize the module
  //
  //            if (sound_modules[i]->Init(mission))
  //            {
  //                sound_module = sound_modules[i];
  //                return;
  //            }
  //        }
  //    }
End;

// Initialize music according to snd_musicdevice.
// There is only one: The music is played by an emulated Sound Blaster (OPL3)

Procedure InitMusicModule();
Begin
  If (Not I_OPL_InitMusic(snd_samplerate)) Then exit;
  If (Not OPL_BASS_Init(snd_samplerate)) Then Begin
    writeln(stderr, 'I_InitSound: Unable to create the music stream.');
    I_OPL_ShutdownMusic();
  End;
End;

Procedure I_InitSound(mission: GameMission_t);
Var
  sound_available: boolean;
Begin
  //   boolean nosound, nosfx, nomusic, nomusicpacks;
  //
  //    //!
  //    // @vanilla
  //    //
  //    // Disable all sound output.
  //    //
  //
  //    nosound = M_CheckParm("-nosound") > 0;
  //
  //    //!
  //    // @vanilla
  //    //
  //    // Disable sound effects.
  //    //
  //
  //    nosfx = M_CheckParm("-nosfx") > 0;
  //
  //    //!
  //    // @vanilla
  //    //
  //    // Disable music.
  //    //
  //
  //    nomusic = M_CheckParm("-nomusic") > 0; --> see below
  //
  //    //!
  //    //
  //    // Disable substitution music packs.
  //    //
  //
  //    nomusicpacks = M_ParmExists("-nomusicpacks");
  //
  //    // Auto configure the music pack directory.
  //    M_SetMusicPackDir();
  //
  //    // Initialize the sound and music subsystems.
  //
  //    if (!nosound && !screensaver_mode)
  //    {
  //        // This is kind of a hack. If native MIDI is enabled, set up
  //        // the TIMIDITY_CFG environment variable here before SDL_mixer
  //        // is opened.
  //
  //        if (!nomusic
  //         && (snd_musicdevice == SNDDEVICE_GENMIDI
  //          || snd_musicdevice == SNDDEVICE_GUS))
  //        {
  //            I_InitTimidityConfig();
  //        }
  //
  //        if (!nosfx)
  //        {
  sound_available := InitSfxModule(mission);
  //        }
  //

  //!
  // @vanilla
  //
  // Disable music.
  //
  If (sound_available) And (Not M_ParmExists('-nomusic')) Then Begin
    InitMusicModule();
  End;
  //
  //        // We may also have substitute MIDIs we can load.
  //        if (!nomusicpacks && music_module != NULL)
  //        {
  //            music_packs_active = music_pack_module.Init();
  //        }
  //    }
  //    // [crispy] print the SDL audio backend
  //    {
  //	const char *driver_name = SDL_GetCurrentAudioDriver();
  //
  //	fprintf(stderr, "I_InitSound: SDL audio driver is %s\n", driver_name ? driver_name : "none");
  //    }
End;

Procedure I_ShutdownSound();
Begin
  //    if (sound_module != NULL)
  //    {
  {      sound_module->} I_SDL_ShutdownSound;
  //    }
  //
  //    if (music_packs_active)
  //    {
  //        music_pack_module.Shutdown();
  //    }
  //
  //#ifndef DISABLE_SDL2MIXER
  //    music_sdl_module.Shutdown();
  //
  //    if (music_module == &music_sdl_module)
  //    {
  //        return;
  //    }
  //#endif
  //
  //    if (music_module != NULL)
  //    {
  //        music_module->Shutdown();
  //    }
End;

Function I_GetSfxLumpNum(sfxinfo: Psfxinfo_t): int;
Begin
  //     if (sound_module != NULL)
  //    {
  result := {sound_module->} I_SDL_GetSfxLumpNum(sfxinfo);
  //    }
  //    else
  //    {
  //        return 0;
  //    }
End;

Procedure CheckVolumeSeparation(Var vol, sep: int);
Begin
  If (sep < 0) Then Begin
    sep := 0;
  End
  Else If (sep > 254) Then Begin
    sep := 254;
  End;

  If (vol < 0) Then Begin
    vol := 0;
  End
  Else If (vol > 127) Then Begin
    vol := 127;
  End;
End;

Function I_StartSound(sfxinfo: Psfxinfo_t; channel: int; vol: int; sep: int;
  pitch: int): int;
Begin
  //  if (sound_module != NULL)
  //      {
  CheckVolumeSeparation(vol, sep);
  result := {sound_module->} I_SDL_StartSound(sfxinfo, channel, vol, sep, pitch);
  //      }
  //      else
  //      {
  //          return 0;
  //      }
End;

Procedure I_InitMusic();
Begin
  // Nothing to do, see I_InitSound
End;

Procedure I_ShutdownMusic();
Begin
  // First the output (this waits until the sound thread is done), then the data
  OPL_BASS_Shutdown();
  I_OPL_ShutdownMusic();
End;

Procedure I_SetMusicVolume(volume: int);
Begin
  I_OPL_SetMusicVolume(volume);
End;

Procedure I_PauseSong();
Begin
  I_OPL_PauseSong();
End;

Procedure I_ResumeSong();
Begin
  I_OPL_ResumeSong();
End;

Function I_RegisterSong(data: Pointer; len: int): Pointer;
Begin
  result := I_OPL_RegisterSong(data, len);
End;

Procedure I_UnRegisterSong(handle: Pointer);
Begin
  I_OPL_UnRegisterSong(handle);
End;

Procedure I_PlaySong(handle: Pointer; looping: boolean);
Begin
  I_OPL_PlaySong(handle, looping);
End;

Procedure I_StopSong();
Begin
  I_OPL_StopSong();
End;

Function I_MusicIsPlaying(): boolean;
Begin
  result := I_OPL_MusicIsPlaying();
End;

Finalization

  // If the window is closed, nobody calls S_Shutdown
  I_ShutdownMusic();

End.

