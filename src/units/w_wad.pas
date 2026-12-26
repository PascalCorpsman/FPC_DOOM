(*
 * Idee: Den Ganzen Speichermanager lassen wir mal schön aus, es wird einfach
 *       die .wad Datei in einem Byte Puffer gehalten und direkt darauf gearbeitet
 *       Alle Anfragen werden als Addressen in diesen Speicher oder NIL beantwortet
 *
 * TODO: Die Lumps sollten via Suchbaum "schneller" gefunden werden, aktuel 1:1 Suche
 *)
Unit w_wad;

{$MODE ObjFPC}{$H+}

Interface

Uses
  ufpc_doom_types, Classes, SysUtils;

Type
  lumpindex_t = int;

  lumpinfo_t = Record

    name: String; // Der wird als Uppercase initialisiert !
    wad_file: String;
    //    int		position;
    size: int;
    //    void       *cache;

    // Used for hash table lookups
//    next: lumpindex_t;
  End;

  (*
   * Alle Functionen aus der .h Datei sind schon mal "Portiert" aber nicht alle
   * implementiert
   *)

Function W_AddFile(filename: String): Boolean;
Procedure W_ResetAndFreeALL; // Reset everything, like brand as new..
Procedure W_Reload();

Function W_CheckNumForName(name: String): lumpindex_t;
Function W_GetNumForName(name: String): lumpindex_t;
Function W_CheckNumForNameFromTo(Const name: String; afrom, ato: int): lumpindex_t;

Function W_LumpLength(lump: lumpindex_t): int;
Procedure W_ReadLump(lump: lumpindex_t; dest: Pointer);

Function W_CacheLumpNum(lumpnum: lumpindex_t; tag: int): Pointer;
Function W_CacheLumpName(name: String; tag: int): Pointer;

Procedure W_GenerateHashTable();

Function W_LumpNameHash(Const s: String): unsigned_int;

Procedure W_ReleaseLumpNum(lump: lumpindex_t);
Procedure W_ReleaseLumpName(Const name: String);

Function W_WadNameForLump(Const lump: lumpinfo_t): String;
Function W_IsIWADLump(Const lump: lumpinfo_t): Boolean;

//function W_GetWADFileNames():TStrings;

Var
  lumpinfo: Array Of lumpinfo_t; // Wird für jeden Lump mit angelegt

  LumpDefaultFakePal: PByte = Nil; // Faked Color palette (valid for 256 Colors, RGB)

Implementation

Uses
  FileUtil
  , i_system
  ;

Type

  // Das Format wie es in der .wad Datei liegt, darf nicht geändert werden !
  TLump = Packed Record
    filepos: int;
    size: int;
    name: Array[0..7] Of char;
  End;

  // Das Interne Format arbeitet mit Pointern, so dass evtl. nachgeladene lumps identisch behandelt werden können ;)
  TLumpData = Record
    DataPos: PByte;
    Size: int;
    Name: String; // Der wird als lowercase initialisiert !
  End;

Var
  WadFilename: String = '';
  WadMem: Array Of Byte = Nil; // Das .Wad File als Array im Speicher ohne weiteren Schnickschnack
  Lumps: Array Of TLumpData = Nil; // Liste aller Lumps und ihrer Positionen in WadMem
  PatchLumps: Array Of Array Of Byte = Nil; // Puffer für nachträglich rein gepatchte Lumps

Type
  TWadHeader = Packed Record
    // Should be "IWAD" or "PWAD".
    identification: Array[0..3] Of char;
    numlumps: int;
    infotableofs: int;
  End;

  (*
   * Lädt einen lump aus dem Lumps Ordner und Patcht ihn in die Lump liste
   * so als wäre er schon immer da gewesen ;) Die DOOM Engine hat keine Chance
   * einen Unterschied zu erkennen.
   *)

Procedure PatchLump(LumpFile: String);
Var
  LumpName: String;
  LumpIndex: lumpindex_t;
  m: TMemoryStream;
Begin
  LumpName := ExtractFileName(LumpFile);
  LumpName := copy(LumpName, 1, pos('.', LumpName) - 1);
  LumpIndex := W_CheckNumForName(LumpName);
  If LumpIndex = -1 Then Begin
    writeln('Could not patch: ' + LumpFile + ', lump does not exist in wad file.');
    exit;
  End;
  // Anlegen eines Datenpuffers für den "ersatz" lump
  setlength(PatchLumps, high(PatchLumps) + 2);
  m := TMemoryStream.Create;
  m.LoadFromFile(LumpFile);
  setlength(PatchLumps[high(PatchLumps)], m.Size);
  m.Read(PatchLumps[high(PatchLumps)][0], m.Size);
  // Ersetzen des Originals mit der Gepatchten / geladenen Version ;)
  lumpinfo[LumpIndex].wad_file := LumpFile;
  lumpinfo[LumpIndex].size := m.size;
  Lumps[LumpIndex].DataPos := @PatchLumps[high(PatchLumps)][0];
  Lumps[LumpIndex].size := m.size;
  m.free;
End;

Function W_AddFile(filename: String): Boolean;
Var
  m: TMemoryStream;
  Header: TWadHeader;
  i: Integer;
  FileLumps: Array Of TLump;
  sl: TStringList;
Begin
  If WadFilename = filename Then Begin
    result := true;
    exit; // Wir versuchen 2 mal das Selbe File zu laden
  End;
  If assigned(WadMem) Then Begin
    Raise exception.Create('Error, es ist bereits ein .wad geladen');
  End;
  result := false;
  If (filename[1] = '~') Then Begin
    Raise exception.create('Nicht implementiert');
  End;
  WadFilename := filename;
  // 1. Laden des .wad files in den Speicher
  m := TMemoryStream.Create;
  m.LoadFromFile(filename);
  setlength(WadMem, m.Size);
  m.Read(WadMem[0], m.Size);
  m.Position := 0;
  header.identification := '';
  m.Read(Header, SizeOf(TWadHeader));
  If (header.identification <> 'IWAD') Then Begin
    // Homebrew levels?
    If (header.identification <> 'PWAD') Then Begin
      m.free;
      I_Error(format('Wad file %s doesn''t have IWAD or PWAD id' + LineEnding, [filename]));
    End;
    // ???modifiedgame = true;
  End;

  // Vanilla Doom doesn't like WADs with more than 4046 lumps
  // https://www.doomworld.com/vb/post/1010985
  // [crispy] disable PWAD lump number limit
  If (header.identification = 'PWAD') And (header.numlumps > 4046) And false Then Begin
    m.free;
    I_Error(format('Error: Vanilla limit for lumps in a WAD is 4046, PWAD %s has %d', [filename, header.numlumps]));
  End;
  FileLumps := Nil;
  setlength(FileLumps, Header.numlumps);
  setlength(Lumps, Header.numlumps);
  m.Position := Header.infotableofs;
  m.Read(FileLumps[0], sizeof(TLump) * Header.numlumps);
  setlength(lumpinfo, length(Lumps));
  For i := 0 To high(Lumps) Do Begin
    lumpinfo[i].wad_file := filename;
    lumpinfo[i].name := UpperCase(FileLumps[i].name);
    lumpinfo[i].size := FileLumps[i].size;
    Lumps[i].name := LowerCase(FileLumps[i].name);
    Lumps[i].DataPos := @WadMem[FileLumps[i].filepos];
    Lumps[i].size := FileLumps[i].size;
  End;
  setlength(FileLumps, 0);
  m.free;
  (*
   * ggf nachladen / ersetzen der Lumps durch "externe" Hacks ;)
   *)
  For i := 0 To high(PatchLumps) Do
    setlength(PatchLumps[i], 0);
  setlength(PatchLumps, 0);
  sl := findallfiles('lumps', '*.lump', false);
  For i := 0 To sl.Count - 1 Do Begin
    PatchLump(sl[i]);
  End;
  sl.free;

  result := true;
End;

Procedure W_ResetAndFreeALL;
Var
  i: Integer;
Begin
  setlength(lumpinfo, 0);

  WadFilename := '';
  setlength(WadMem, 0);
  setlength(Lumps, 0);
  For i := 0 To high(PatchLumps) Do
    setlength(PatchLumps[i], 0);
  setlength(PatchLumps, 0);
End;

// The Doom reload hack. The idea here is that if you give a WAD file to -file
// prefixed with the ~ hack, that WAD file will be reloaded each time a new
// level is loaded. This lets you use a level editor in parallel and make
// incremental changes to the level you're working on without having to restart
// the game after every change.
// But: the reload feature is a fragile hack...

Procedure W_Reload;
Begin
  //    char *filename;
  //    lumpindex_t i;
  //
  //    if (reloadname == NULL)
  //    {
  //        return;
  //    }
  //
  //    // We must free any lumps being cached from the PWAD we're about to reload:
  //    for (i = reloadlump; i < numlumps; ++i)
  //    {
  //        if (lumpinfo[i]->cache != NULL)
  //        {
  //            Z_Free(lumpinfo[i]->cache);
  //        }
  //    }
  //
  //    // Reset numlumps to remove the reload WAD file:
  //    numlumps = reloadlump;
  //
  //    // Now reload the WAD file.
  //    filename = reloadname;
  //
  //    W_CloseFile(reloadhandle);
  //    free(reloadlumps);
  //
  //    reloadname = NULL;
  //    reloadlump = -1;
  //    reloadhandle = NULL;
  //    W_AddFile(filename);
  //    free(filename);

  // The WAD directory has changed, so we have to regenerate the
  // fast lookup hashtable:
  W_GenerateHashTable();
End;

//
// W_CheckNumForName
// Returns -1 if name not found.
//

Function W_CheckNumForName(name: String): lumpindex_t;
Var
  i: Integer;
Begin
  result := -1;
  // TODO: Das mittels eines Suchbaums oder was anderem Machen !
  name := LowerCase(name);
  // Scan backwards, so that later lumps override earlier ones
  For i := high(Lumps) Downto 0 Do Begin
    If Lumps[i].name = name Then Begin
      result := i;
      exit;
    End;
  End;
End;

//
// W_GetNumForName
// Calls W_CheckNumForName, but bombs out if not found.
//

Function W_GetNumForName(name: String): lumpindex_t;
Var
  i: lumpindex_t;
Begin
  result := -1;
  i := W_CheckNumForName(name);
  If (i < 0) Then Begin
    I_Error(format('W_GetNumForName: %s not found!', [name]));
  End;
  result := i;
End;

Function W_CheckNumForNameFromTo(Const name: String; afrom, ato: int
  ): lumpindex_t;
Var
  i: int;
Begin
  For i := afrom Downto ato Do Begin
    If lumpinfo[i].name = UpperCase(name) Then Begin
      result := i;
      exit;
    End;
  End;
  result := -1;
End;

Function W_LumpLength(lump: lumpindex_t): int;
Begin
  result := -1; // Länge 0 wäre theoretisch gültig ..
  If (Lump >= 0) And (lump <= High(Lumps)) Then Begin
    result := Lumps[lump].size;
  End;
End;

Procedure W_ReadLump(lump: lumpindex_t; dest: Pointer);
Var
  i: integer;
  dest_p, source_p: PByte;
Begin
  dest_p := dest;
  source_p := Lumps[lump].DataPos;
  // TODO: Das könnte man auch mittels move machen ...
  For i := 0 To Lumps[lump].size - 1 Do Begin
    dest_p^ := source_p^;
    inc(dest_p);
    inc(source_p);
  End;
End;

//
// W_CacheLumpNum
//
// Load a lump into memory and return a pointer to a buffer containing
// the lump data.
//
// 'tag' is the type of zone memory buffer to allocate for the lump
// (usually PU_STATIC or PU_CACHE).  If the lump is loaded as
// PU_STATIC, it should be released back using W_ReleaseLumpNum
// when no longer needed (do not use Z_ChangeTag).
//

Function W_CacheLumpName(name: String; tag: int): Pointer;
Var
  index: lumpindex_t;
Begin
  result := Nil;
  index := W_CheckNumForName(name);
  If index >= 0 Then Begin
    result := Lumps[index].DataPos;
  End;
End;

Function W_CacheLumpNum(lumpnum: lumpindex_t; tag: int): Pointer;
Begin
  result := Nil;
  If (lumpnum >= 0) And (lumpnum <= High(Lumps)) Then Begin
    result := Lumps[lumpnum].DataPos;
  End
  Else Begin
    I_Error(format('W_CacheLumpNum: %i >= numlumps', [lumpnum]));
  End;
End;

// Generate a hash table for fast lookups

Procedure W_GenerateHashTable;
Begin
  //   lumpindex_t i;
  //
  //    // Free the old hash table, if there is one:
  //    if (lumphash != NULL)
  //    {
  //        Z_Free(lumphash);
  //    }
  //
  //    // Generate hash table
  //    if (numlumps > 0)
  //    {
  //        lumphash = Z_Malloc(sizeof(lumpindex_t) * numlumps, PU_STATIC, NULL);
  //
  //        for (i = 0; i < numlumps; ++i)
  //        {
  //            lumphash[i] = -1;
  //        }
  //
  //        for (i = 0; i < numlumps; ++i)
  //        {
  //            unsigned int hash;
  //
  //            hash = W_LumpNameHash(lumpinfo[i]->name) % numlumps;
  //
  //            // Hook into the hash table
  //
  //            lumpinfo[i]->next = lumphash[hash];
  //            lumphash[hash] = i;
  //        }
  //    }
End;

// Hash function used for lump names.

Function W_LumpNameHash(Const s: String): unsigned_int;
Var
  i: unsigned_int;
Begin
  // This is the djb2 string hash function, modded to work on strings
  // that have a maximum length of 8.
  result := 5381;
  For i := 1 To length(s) Do Begin
    result := ((result Shl 5) Xor result) Xor ord(Uppercase(s[i])[1]);
  End;
End;

Procedure W_ReleaseLumpNum(lump: lumpindex_t);
Begin
  // Nichts zu tun
End;

Procedure W_ReleaseLumpName(Const name: String);
Begin
  // Nichts zu tun
End;

Function W_WadNameForLump(Const lump: lumpinfo_t): String;
Begin
  result := ExtractFileName(lump.wad_file);
End;

Function W_IsIWADLump(Const lump: lumpinfo_t): Boolean;
Begin
  result := lump.wad_file = lumpinfo[0].wad_file;
End;

// Taken from doom.wad ;)
Const
  DefaultFakePal: Array[0..255, 0..2] Of byte =
  (
    ($00, $00, $00), ($1F, $17, $0B), ($17, $0F, $07), ($4B, $4B, $4B), ($FF, $FF, $FF), ($1B, $1B, $1B), ($13, $13, $13), ($0B, $0B, $0B),
    ($07, $07, $07), ($2F, $37, $1F), ($23, $2B, $0F), ($17, $1F, $07), ($0F, $17, $00), ($4F, $3B, $2B), ($47, $33, $23), ($3F, $2B, $1B),
    ($FF, $B7, $B7), ($F7, $AB, $AB), ($F3, $A3, $A3), ($EB, $97, $97), ($E7, $8F, $8F), ($DF, $87, $87), ($DB, $7B, $7B), ($D3, $73, $73),
    ($CB, $6B, $6B), ($C7, $63, $63), ($BF, $5B, $5B), ($BB, $57, $57), ($B3, $4F, $4F), ($AF, $47, $47), ($A7, $3F, $3F), ($A3, $3B, $3B),
    ($9B, $33, $33), ($97, $2F, $2F), ($8F, $2B, $2B), ($8B, $23, $23), ($83, $1F, $1F), ($7F, $1B, $1B), ($77, $17, $17), ($73, $13, $13),
    ($6B, $0F, $0F), ($67, $0B, $0B), ($5F, $07, $07), ($5B, $07, $07), ($53, $07, $07), ($4F, $00, $00), ($47, $00, $00), ($43, $00, $00),
    ($FF, $EB, $DF), ($FF, $E3, $D3), ($FF, $DB, $C7), ($FF, $D3, $BB), ($FF, $CF, $B3), ($FF, $C7, $A7), ($FF, $BF, $9B), ($FF, $BB, $93),
    ($FF, $B3, $83), ($F7, $AB, $7B), ($EF, $A3, $73), ($E7, $9B, $6B), ($DF, $93, $63), ($D7, $8B, $5B), ($CF, $83, $53), ($CB, $7F, $4F),
    ($BF, $7B, $4B), ($B3, $73, $47), ($AB, $6F, $43), ($A3, $6B, $3F), ($9B, $63, $3B), ($8F, $5F, $37), ($87, $57, $33), ($7F, $53, $2F),
    ($77, $4F, $2B), ($6B, $47, $27), ($5F, $43, $23), ($53, $3F, $1F), ($4B, $37, $1B), ($3F, $2F, $17), ($33, $2B, $13), ($2B, $23, $0F),
    ($EF, $EF, $EF), ($E7, $E7, $E7), ($DF, $DF, $DF), ($DB, $DB, $DB), ($D3, $D3, $D3), ($CB, $CB, $CB), ($C7, $C7, $C7), ($BF, $BF, $BF),
    ($B7, $B7, $B7), ($B3, $B3, $B3), ($AB, $AB, $AB), ($A7, $A7, $A7), ($9F, $9F, $9F), ($97, $97, $97), ($93, $93, $93), ($8B, $8B, $8B),
    ($83, $83, $83), ($7F, $7F, $7F), ($77, $77, $77), ($6F, $6F, $6F), ($6B, $6B, $6B), ($63, $63, $63), ($5B, $5B, $5B), ($57, $57, $57),
    ($4F, $4F, $4F), ($47, $47, $47), ($43, $43, $43), ($3B, $3B, $3B), ($37, $37, $37), ($2F, $2F, $2F), ($27, $27, $27), ($23, $23, $23),
    ($77, $FF, $6F), ($6F, $EF, $67), ($67, $DF, $5F), ($5F, $CF, $57), ($5B, $BF, $4F), ($53, $AF, $47), ($4B, $9F, $3F), ($43, $93, $37),
    ($3F, $83, $2F), ($37, $73, $2B), ($2F, $63, $23), ($27, $53, $1B), ($1F, $43, $17), ($17, $33, $0F), ($13, $23, $0B), ($0B, $17, $07),
    ($BF, $A7, $8F), ($B7, $9F, $87), ($AF, $97, $7F), ($A7, $8F, $77), ($9F, $87, $6F), ($9B, $7F, $6B), ($93, $7B, $63), ($8B, $73, $5B),
    ($83, $6B, $57), ($7B, $63, $4F), ($77, $5F, $4B), ($6F, $57, $43), ($67, $53, $3F), ($5F, $4B, $37), ($57, $43, $33), ($53, $3F, $2F),
    ($9F, $83, $63), ($8F, $77, $53), ($83, $6B, $4B), ($77, $5F, $3F), ($67, $53, $33), ($5B, $47, $2B), ($4F, $3B, $23), ($43, $33, $1B),
    ($7B, $7F, $63), ($6F, $73, $57), ($67, $6B, $4F), ($5B, $63, $47), ($53, $57, $3B), ($47, $4F, $33), ($3F, $47, $2B), ($37, $3F, $27),
    ($FF, $FF, $73), ($EB, $DB, $57), ($D7, $BB, $43), ($C3, $9B, $2F), ($AF, $7B, $1F), ($9B, $5B, $13), ($87, $43, $07), ($73, $2B, $00),
    ($FF, $FF, $FF), ($FF, $DB, $DB), ($FF, $BB, $BB), ($FF, $9B, $9B), ($FF, $7B, $7B), ($FF, $5F, $5F), ($FF, $3F, $3F), ($FF, $1F, $1F),
    ($FF, $00, $00), ($EF, $00, $00), ($E3, $00, $00), ($D7, $00, $00), ($CB, $00, $00), ($BF, $00, $00), ($B3, $00, $00), ($A7, $00, $00),
    ($9B, $00, $00), ($8B, $00, $00), ($7F, $00, $00), ($73, $00, $00), ($67, $00, $00), ($5B, $00, $00), ($4F, $00, $00), ($43, $00, $00),
    ($E7, $E7, $FF), ($C7, $C7, $FF), ($AB, $AB, $FF), ($8F, $8F, $FF), ($73, $73, $FF), ($53, $53, $FF), ($37, $37, $FF), ($1B, $1B, $FF),
    ($00, $00, $FF), ($00, $00, $E3), ($00, $00, $CB), ($00, $00, $B3), ($00, $00, $9B), ($00, $00, $83), ($00, $00, $6B), ($00, $00, $53),
    ($FF, $FF, $FF), ($FF, $EB, $DB), ($FF, $D7, $BB), ($FF, $C7, $9B), ($FF, $B3, $7B), ($FF, $A3, $5B), ($FF, $8F, $3B), ($FF, $7F, $1B),
    ($F3, $73, $17), ($EB, $6F, $0F), ($DF, $67, $0F), ($D7, $5F, $0B), ($CB, $57, $07), ($C3, $4F, $00), ($B7, $47, $00), ($AF, $43, $00),
    ($FF, $FF, $FF), ($FF, $FF, $D7), ($FF, $FF, $B3), ($FF, $FF, $8F), ($FF, $FF, $6B), ($FF, $FF, $47), ($FF, $FF, $23), ($FF, $FF, $00),
    ($A7, $3F, $00), ($9F, $37, $00), ($93, $2F, $00), ($87, $23, $00), ($4F, $3B, $27), ($43, $2F, $1B), ($37, $23, $13), ($2F, $1B, $0B),
    ($00, $00, $53), ($00, $00, $47), ($00, $00, $3B), ($00, $00, $2F), ($00, $00, $23), ($00, $00, $17), ($00, $00, $0B), ($00, $00, $00),
    ($FF, $9F, $43), ($FF, $E7, $4B), ($FF, $7B, $FF), ($FF, $00, $FF), ($CF, $00, $CF), ($9F, $00, $9B), ($6F, $00, $6B), ($A7, $6B, $6B)
    );

Var
  i: integer;

Initialization

  LumpDefaultFakePal := @DefaultFakePal;

Finalization

  For i := 0 To high(PatchLumps) Do Begin
    setlength(PatchLumps[i], 0);
  End;
  setlength(PatchLumps, 0);

End.

