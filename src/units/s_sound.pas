Unit s_sound;

{$MODE ObjFPC}{$H+}

Interface

Uses
  ufpc_doom_types, Classes, SysUtils
  , sounds, info_types
  ;

Var
  // Maximum volume of a sound effect.
  // Internal default is max out of 0-15.
  sfxVolume: integer = 8;

  // Maximum volume of music.
  musicVolume: integer = 8;

//
// Initializes sound stuff, including volume
// Sets channels, SFX and music volume,
//  allocates channel buffer, sets S_sfx lookup.
//
Procedure S_Init(_sfxVolume: int; _musicVolume: int);

Procedure S_StartSound(origin_p: Pointer; sfx_id: sfxenum_t);
Procedure S_StartSoundOptional(origin_p: Pointer; sfx_id: sfxenum_t; old_sfx_id: sfxenum_t);
Procedure S_StartMusic(m_id: musicenum_t);
Procedure S_ChangeMusic(music_id: musicenum_t; looping: boolean);
Procedure S_RestartMusic(); // [crispy] in C this is S_ChangeMusic(0, 2)
Procedure S_StopMusic();

Procedure S_SetMusicVolume(volume: int);
Procedure S_SetSfxVolume(volume: int);

Procedure S_ResumeSound();
Procedure S_PauseSound();

Procedure S_Start();
Procedure S_StartSoundOnce(origin_p: Pointer; sfx_id: sfxenum_t);

Procedure S_UnlinkSound(origin: Pmobj_t);
Procedure S_StopSound(origin: Pmobj_t);

Procedure S_Shutdown();

Implementation

Uses
  doomdef, doomstat
  , d_loop, d_mode
  , g_game
  , i_sound, i_system, i_oplmusic
  , w_wad
  ;

Var
  // Internal volume level, ranging from 0-127
  snd_SfxVolume: integer = 64;

  // Whether songs are mus_paused
  mus_paused: Boolean = false;

  // Music currently being played
  mus_playing: Pmusicinfo_t = Nil;

  prevmap: int = -1;

Procedure S_Init(_sfxVolume: int; _musicVolume: int);
Var
  i: musicenum_t;
Begin
  If (gameversion = exe_doom_1_666) Then Begin
    If (logical_gamemission = doom) Then Begin
      I_SetOPLDriverVer(opl_doom1_1_666);
    End
    Else Begin
      I_SetOPLDriverVer(opl_doom2_1_666);
    End;
  End
  Else Begin
    I_SetOPLDriverVer(opl_doom_1_9);
  End;

  //    I_PrecacheSounds(S_sfx, NUMSFX);

  S_SetSfxVolume(_sfxVolume);
  S_SetMusicVolume(_musicVolume);

  //    // Allocating the internal channels for mixing
  //    // (the maximum numer of sounds rendered
  //    // simultaneously) within zone memory.
  //    // [crispy] variable number of sound channels
  //    channels = I_Realloc(NULL, snd_channels*sizeof(channel_t));
  //    sobjs = I_Realloc(NULL, snd_channels*sizeof(degenmobj_t));
  //
  //    // Free all channels for use
  //    for (i=0 ; i<snd_channels ; i++)
  //    {
  //        channels[i].sfxinfo = 0;
  //    }

  // no sounds are playing, and they are not mus_paused
  mus_paused := false;

  // [crispy] initialize dedicated music tracks for the 4th episode
  For i := mus_e4m1 To mus_e6m9 Do Begin
    S_music[i].lumpnum := W_CheckNumForName('d_' + S_music[i].name);
  End;

  //    // [crispy] add support for alternative music tracks for Final Doom's
  //    // TNT and Plutonia as introduced in DoomMetalVol5.wad
  //    S_RegisterAltMusic();
  //
  //    // [crispy] handle stereo separation for mono-sfx and flipped levels
  //    S_UpdateStereoSeparation();
End;

Procedure S_SetMusicVolume(volume: int);
Begin
  If (volume < 0) Or (volume > 127) Then Begin
    I_Error(format('Attempt to set music volume at %d', [volume]));
  End;

  // [crispy] [JN] Fixed bug when music was hearable with zero volume
  If (musicVolume = 0) Then Begin
    S_PauseSound();
  End
  Else If (paused = 0) Then Begin
    S_ResumeSound();
  End;

  I_SetMusicVolume(volume);
End;

Procedure S_SetSfxVolume(volume: int);
Begin
  If (volume < 0) Or (volume > 127) Then Begin
    I_Error(format('Attempt to set sfx volume at %d', [volume]));
  End;

  snd_SfxVolume := volume;
End;

procedure S_StartSound(origin_p: Pointer; sfx_id: sfxenum_t);
Var
  sfx: ^sfxinfo_t;
  origin: Pmobj_t;
  //  int rc;
  //  int sep;
  //  int pitch;
  //  int cnum;
  volume: int;

Begin
  origin := origin_p;
  volume := snd_SfxVolume;

    // [crispy] make non-fatal, consider zero volume
  If (sfx_id = sfx_None) Or (snd_SfxVolume = 0) Or (nodrawers And singletics) Then Begin
    exit;
  End;
  //  // check for bogus sound #
  //  if (sfx_id < 1 || sfx_id > NUMSFX)
  //  {
  //      I_Error("Bad sfx #: %d", sfx_id);
  //  }

  sfx := @S_sfx[integer(sfx_id)];

  //  // Initialize sound parameters
  //  pitch = NORM_PITCH;
  If assigned(sfx^.link) Then Begin
    volume := volume + sfx^.volume;
    //      pitch = sfx->pitch;

    If (volume < 1) Then exit;

    If (volume > snd_SfxVolume) Then Begin
      volume := snd_SfxVolume;
    End;
  End;
  //
  //
  //  // Check to see if it is audible,
  //  //  and if not, modify the params
  //  if (origin && origin != players[displayplayer].mo && origin != players[displayplayer].so) // [crispy] weapon sound source
  //  {
  //      rc = S_AdjustSoundParams(players[displayplayer].mo,
  //                               origin,
  //                               &volume,
  //                               &sep);
  //
  //      if (origin->x == players[displayplayer].mo->x
  //       && origin->y == players[displayplayer].mo->y)
  //      {
  //          sep = NORM_SEP;
  //      }
  //
  //      if (!rc)
  //      {
  //          return;
  //      }
  //  }
  //  else
  //  {
  //      sep = NORM_SEP;
  //  }
  //
  //  // hacks to vary the sfx pitches
  //  if (sfx_id >= sfx_sawup && sfx_id <= sfx_sawhit)
  //  {
  //      pitch += 8 - (M_Random()&15);
  //  }
  //  else if (sfx_id != sfx_itemup && sfx_id != sfx_tink)
  //  {
  //      pitch += 16 - (M_Random()&31);
  //  }
  //  pitch = Clamp(pitch);

  // kill old sound
  If (crispy.soundfull = 0) Or assigned(origin) Or (gamestate <> GS_LEVEL) Then Begin
    S_StopSound(origin);
  End;

  //  // try to find a channel
  //  cnum = S_GetChannel(origin, sfx);
  //
  //  if (cnum < 0)
  //  {
  //      return;
  //  }
  //
  //  // increase the usefulness
  //  if (sfx->usefulness++ < 0)
  //  {
  //      sfx->usefulness = 1;
  //  }

  If (sfx^.lumpnum < 0) Then Begin
    sfx^.lumpnum := I_GetSfxLumpNum(sfx);
  End;

  //  channels[cnum].pitch = pitch;
  //  channels[cnum].handle =
  I_StartSound(sfx, 0, volume, 0, NORM_PITCH);
End;

procedure S_StartSoundOptional(origin_p: Pointer; sfx_id: sfxenum_t;
  old_sfx_id: sfxenum_t);
Begin
  // Umleiten nach Bass ?
  If (I_GetSfxLumpNum(@S_sfx[integer(sfx_id)]) <> -1) Then Begin
    S_StartSound(origin_p, sfx_id);
  End
  Else If (old_sfx_id <> sfx_None) Then Begin // Play a fallback?
    S_StartSound(origin_p, old_sfx_id);
  End;
End;

procedure S_StartMusic(m_id: musicenum_t);
Begin
  S_ChangeMusic(m_id, false);
End;

// The second half of S_ChangeMusic in C

Procedure PlayMusic(music: Pmusicinfo_t; looping: boolean);
Var
  data: Pointer;
Begin
  // shutdown old music
  S_StopMusic();

  data := W_CacheLumpNum(music^.lumpnum, 0);

  music^.handle := I_RegisterSong(data, W_LumpLength(music^.lumpnum));
  I_PlaySong(music^.handle, looping);

  // [crispy] log played music
  writeln(format('S_ChangeMusic: %s (%s)', [lumpinfo[music^.lumpnum].name,
    W_WadNameForLump(lumpinfo[music^.lumpnum])]));

  mus_playing := music;
End;

procedure S_ChangeMusic(music_id: musicenum_t; looping: boolean);
Var
  musicnum, intro, introa: int;
  music: Pmusicinfo_t;
Begin
  musicnum := int(music_id);

  If (gamestate <> GS_LEVEL) Then Begin
    prevmap := -1;
  End;

  // [crispy] play no music if this is not the right map
  If (nodrawers) And (singletics) And (Not demo_gotonextlvl) Then exit;

  // The Doom IWAD file has two versions of the intro music: d_intro
  // and d_introa.  The latter is used for OPL playback.

  If (music_id = mus_intro) Then Begin
    intro := W_CheckNumForName('d_intro');
    introa := W_CheckNumForName('d_introa');
    // [crispy] if D_INTRO is from a PWAD, and D_INTROA is from a different WAD file, play the former
    If (introa >= 0) And ((intro < 0) Or W_IsIWADLump(lumpinfo[intro]) Or
      (lumpinfo[intro].wad_file = lumpinfo[introa].wad_file)) Then Begin
      musicnum := int(mus_introa);
    End;
  End;

  // [crispy] prevent music number under- and overflows
  If (musicnum <= int(mus_None)) Or ((gamemode = commercial) And (musicnum < int(mus_runnin))) Or
    (musicnum >= int(NUMMUSIC)) Or ((gamemode <> commercial) And (musicnum >= int(mus_runnin))) Or
    (S_music[musicenum_t(musicnum)].lumpnum = -1) Then Begin
    If (gamemode = commercial) Then Begin
      musicnum := int(mus_runnin) + (musicnum Mod (int(mus_nrftl1) - int(mus_runnin)));
    End
    Else Begin
      musicnum := int(mus_e1m1) + (musicnum Mod (int(mus_e4m1) - int(mus_e1m1)));
    End;
  End;

  music := @S_music[musicenum_t(musicnum)];

  If (mus_playing = music) Then exit;

  // get lumpnum if neccessary
  If (music^.lumpnum <= 0) Then Begin
    music^.lumpnum := W_CheckNumForName('d_' + music^.name);
    // in C this is a fatal error, but nobody needs to stop playing because of missing music
    If (music^.lumpnum < 0) Then Begin
      writeln(format('S_ChangeMusic: d_%s not found', [music^.name]));
      music^.lumpnum := 0;
      S_StopMusic();
      exit;
    End;
  End;

  PlayMusic(music, looping);
End;

// [crispy] restart current music if IDMUS00 is entered

Procedure S_RestartMusic();
Begin
  If assigned(mus_playing) Then Begin
    PlayMusic(mus_playing, true);
  End;
End;

Procedure S_StopMusic();
Begin
  If assigned(mus_playing) Then Begin
    If (mus_paused) Then Begin
      I_ResumeSong();
    End;

    I_StopSong();
    I_UnRegisterSong(mus_playing^.handle);
    mus_playing^.handle := Nil;
    mus_playing := Nil;
  End;
End;

procedure S_ResumeSound;
Begin
  If assigned(mus_playing) And (mus_paused) Then Begin
    I_ResumeSong();
    mus_paused := false;
  End;
End;

procedure S_PauseSound;
Begin
  If assigned(mus_playing) And (Not mus_paused) Then Begin
    I_PauseSong();
    mus_paused := true;
  End;
End;


//
// Per level startup code.
// Kills playing sounds at start of level,
//  determines music if any, changes music.
//

procedure S_Start;
Const
  nmus: Array[1..9, 0..1] Of musicenum_t = (
    (mus_nrftl1, mus_messag),
    (mus_nrftl2, mus_ddtblu),
    (mus_nrftl3, mus_doom),
    (mus_nrftl4, mus_shawn),
    (mus_nrftl5, mus_in_cit),
    (mus_nrftl6, mus_the_da),
    (mus_nrftl7, mus_in_cit),
    (mus_nrftl8, mus_shawn2),
    (mus_nrftl9, mus_ddtbl2)
    );

  spmus: Array[1..9] Of musicenum_t = (
    // Song - Who? - Where?

    mus_e3m4, // American     e4m1
    mus_e3m2, // Romero       e4m2
    mus_e3m3, // Shawn        e4m3
    mus_e1m5, // American     e4m4
    mus_e2m7, // Tim          e4m5
    mus_e2m4, // Romero       e4m6
    mus_e2m6, // J.Anderson   e4m7 CHIRON.WAD
    mus_e2m5, // Shawn        e4m8
    mus_e1m9 // Tim          e4m9
    );
Var
  mnum, sp_mnum: musicenum_t;
  curmap: int;
Begin
  //    // kill all playing sounds at start of level
  //    //  (trust me - a good idea)
  //    for (cnum=0 ; cnum<snd_channels ; cnum++)
  //    {
  //        if (channels[cnum].sfxinfo)
  //        {
  //            S_StopChannel(cnum);
  //        }
  //    }

  // start new music for the level
  If (musicVolume <> 0) Then Begin // [crispy] do not reset pause state at zero music volume
    mus_paused := false;
  End;

  If (gamemode = commercial) Then Begin
    If ((gameepisode = 2) Or (gamemission = pack_nerve)) And (gamemap <= high(nmus)) Then Begin
      mnum := nmus[gamemap, 0];
      If (W_CheckNumForName('d_' + S_music[mnum].name) = -1) Then Begin
        mnum := nmus[gamemap, 1];
      End;
    End
    Else Begin
      // TODO: The Master Levels (mus_mlvlk1 .. mus_mlvlk21) are not ported yet
      mnum := musicenum_t(int(mus_runnin) + gamemap - 1);
    End;
  End
  Else Begin
    If (gameepisode < 4) Or (gameepisode = 5) Or (gameepisode = 6) Or (gamemap > high(spmus)) Then Begin // [crispy] Sigil
      mnum := musicenum_t(int(mus_e1m1) + (gameepisode - 1) * 9 + gamemap - 1);
    End
    Else Begin
      mnum := spmus[gamemap];

      // [crispy] support dedicated music tracks for the 4th episode
      sp_mnum := musicenum_t(int(mus_e1m1) + 3 * 9 + gamemap - 1);

      If (S_music[sp_mnum].lumpnum > 0) Then Begin
        mnum := sp_mnum;
      End;
    End;
  End;

  // [crispy] do not change music if not changing map (preserves IDMUS choice)
  curmap := (gameepisode Shl 8) + gamemap;

  If (prevmap = curmap) Or (nodrawers And singletics And (Not demo_gotonextlvl)) Then exit;

  prevmap := curmap;

  //    // [crispy] reset musinfo data at the start of a new map
  //    memset(&musinfo, 0, sizeof(musinfo));

  S_ChangeMusic(mnum, true);
End;

procedure S_StartSoundOnce(origin_p: Pointer; sfx_id: sfxenum_t);
Begin
  nop();

  //    int cnum;
  //    const sfxinfo_t *const sfx = &S_sfx[sfx_id];
  //
  //    for (cnum = 0; cnum < snd_channels; cnum++)
  //    {
  //        if (channels[cnum].sfxinfo == sfx &&
  //            channels[cnum].origin == origin_p)
  //        {
  //            return;
  //        }
  //    }
  //
  //    S_StartSound(origin_p, sfx_id);
End;

// [crispy] removed map objects may finish their sounds
// When map objects are removed from the map by P_RemoveMobj(), instead of
// stopping their sounds, their coordinates are transfered to "sound objects"
// so stereo positioning and distance calculations continue to work even after
// the corresponding map object has already disappeared.
// Thanks to jeff-d and kb1 for discussing this feature and the former for the
// original implementation idea: https://www.doomworld.com/vb/post/1585325

procedure S_UnlinkSound(origin: Pmobj_t);
Begin
  nop();

  //  int cnum;
  //
  //    if (origin)
  //    {
  //        for (cnum=0 ; cnum<snd_channels ; cnum++)
  //        {
  //            if (channels[cnum].sfxinfo && channels[cnum].origin == origin)
  //            {
  //                degenmobj_t *const sobj = &sobjs[cnum];
  //                sobj->x = origin->x;
  //                sobj->y = origin->y;
  //                sobj->z = origin->z;
  //                channels[cnum].origin = (mobj_t *) sobj;
  //                break;
  //            }
  //        }
  //    }
End;

procedure S_StopSound(origin: Pmobj_t);
Begin
  nop();

  //      int cnum;
  //
  //    for (cnum=0 ; cnum<snd_channels ; cnum++)
  //    {
  //        if (channels[cnum].sfxinfo && channels[cnum].origin == origin)
  //        {
  //            S_StopChannel(cnum);
  //            break;
  //        }
  //    }
End;

procedure S_Shutdown;
Begin
  S_StopMusic();
  I_ShutdownMusic(); // in C this comes second, but here I_ShutdownSound also closes the sound device
  I_ShutdownSound();
End;

End.

