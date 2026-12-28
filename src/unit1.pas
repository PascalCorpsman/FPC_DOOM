(******************************************************************************)
(* FPC_Doom                                                        02.01.2025 *)
(*                                                                            *)
(* Version     : see config.pas                                               *)
(*                                                                            *)
(* Author      : Uwe Schächterle (Corpsman)                                   *)
(*                                                                            *)
(* Support     : www.Corpsman.de                                              *)
(*                                                                            *)
(* Description : FPC-Port of Crispy DOOM                                      *)
(*                                                                            *)
(* License     : See the file license.md, located under:                      *)
(*  https://github.com/PascalCorpsman/Software_Licenses/blob/main/license.md  *)
(*  for details about the license.                                            *)
(*                                                                            *)
(*               It is not allowed to change or remove this text from any     *)
(*               source file of the project.                                  *)
(*                                                                            *)
(* Warranty    : There is no warranty, neither in correctness of the          *)
(*               implementation, nor anything other that could happen         *)
(*               or go wrong, use at your own risk.                           *)
(*                                                                            *)
(* Known Issues: none                                                         *)
(*                                                                            *)
(* History     : 0.01 - Initial version                                       *)
(*                                                                            *)
(******************************************************************************)
Unit Unit1;

{$IFDEF Windows}
(*
 * Seid Bass.pas braucht DOOM ein bisschen mehr, unter Windows kann man das so setzen und dann kann man weiter den Stack Test an lassen.
 *)
{$MAXSTACKSIZE 33554432}
{$ENDIF}

{$MODE objfpc}{$H+}
{$DEFINE DebuggMode}

(*
 * Enable to see how much time is actually taken to "render" a frame
 *)
{.$DEFINE SHOW_RENDERTIME_IN_MS}

(*
 * Enable to see how many ticks per Second are calculated (should be 35)
 * -> Result will be shown in Form caption
 *)
{.$DEFINE CALC_TICKS_PER_SECOND}

Interface

Uses
  Classes, SysUtils, FileUtil, LResources, Forms, Controls, Graphics, Dialogs,
  ExtCtrls,
  OpenGlcontext,
  (*
   * Kommt ein Linkerfehler wegen OpenGL dann: sudo apt-get install freeglut3-dev
   *)
  dglOpenGL // http://wiki.delphigl.com/index.php/dglOpenGL.pas
  , config // Wird eigentlich nicht benötigt, ist nur dazu da um schnell an die Deklaration der Version zu springen
  , ufpc_doom_types // wird eigentlich nicht benötigt, ist nur dazu da um schnell auf alle Crispy.* settings zugreifen zu können
  ;

Type

  TKeyBuffer = Array[0..1] Of Boolean;

  { TForm1 }

  TForm1 = Class(TForm)
    OpenGLControl1: TOpenGLControl;
    Timer1: TTimer;
    Procedure FormCloseQuery(Sender: TObject; Var CanClose: Boolean);
    Procedure FormCreate(Sender: TObject);
    Procedure FormDestroy(Sender: TObject);
    Procedure OpenGLControl1KeyDown(Sender: TObject; Var Key: Word;
      Shift: TShiftState);
    Procedure OpenGLControl1KeyUp(Sender: TObject; Var Key: Word;
      Shift: TShiftState);
    Procedure OpenGLControl1MakeCurrent(Sender: TObject; Var Allow: boolean);
    Procedure OpenGLControl1Paint(Sender: TObject);
    Procedure OpenGLControl1Resize(Sender: TObject);
    Procedure Timer1Timer(Sender: TObject);
  private
    { private declarations }
    fCTRLBuffer: TKeyBuffer;
    fShiftBuffer: TKeyBuffer;
    fKeyIsDown: Array[0..255] Of Boolean; // Alle Tasten, für die ein ev_keydown aber noch kein ev_keyup gesendet wurde
    Procedure ApplicationDeactivate(Sender: TObject);
    Procedure ClearKeyBuffer(Var Buf: TKeyBuffer);
    Procedure CheckKeyDown(Var Key: Word; Var buf: TKeyBuffer; BothKey, Index0Key, Index1Key: Word);
    Procedure CheckKeyUp(Var Key: Word; Var buf: TKeyBuffer; BothKey, Index0Key, Index1Key: Word);
  public
    { public declarations }
  End;

Var
  Form1: TForm1;
  Initialized: Boolean = false; // Wenn True dann ist OpenGL initialisiert

Implementation

{$R *.lfm}

Uses
  LCLType, LCLIntf
  , m_argv
  , d_main, d_event
  , i_video
  , v_video
{$IFDEF CALC_TICKS_PER_SECOND}
  , d_loop
{$ENDIF}
{$IFDEF SHOW_RENDERTIME_IN_MS}
  // If you get a Error that the following unit is not found, please disable the define !
  , uOpenGL_ASCII_Font
{$ENDIF}
  , uopengl_graphikengine
{$IFNDEF LEGACYMODE}
  , uopengl_legacychecker
{$ENDIF}
  ;

{ TForm1 }

Var
  allowcnt: Integer = 0;

{$IFNDEF LEGACYMODE}

Procedure OnOpenGLLegacyCall(Severity: GLuint; aMessage: String);
Begin
  Initialized := false;
  showmessage(
    format('Error, unallowed OpenGL legacy call: %d = %s', [Severity, aMessage])
    );
  halt;
End;
{$ENDIF}

Procedure TForm1.OpenGLControl1MakeCurrent(Sender: TObject; Var Allow: boolean);
Begin
  If allowcnt > 2 Then Begin
    exit;
  End;
  inc(allowcnt);
  // Sollen Dialoge beim Starten ausgeführt werden ist hier der Richtige Zeitpunkt
  If allowcnt = 1 Then Begin
    // Init dglOpenGL.pas , Teil 2
    ReadExtensions; // Anstatt der Extentions kann auch nur der Core geladen werden. ReadOpenGLCore;
    ReadImplementationProperties;
{$IFNDEF LEGACYMODE}
    RegisterLegacyCheckerCallback(@OnOpenGLLegacyCall);
{$ENDIF}
  End;
  If allowcnt = 2 Then Begin // Dieses If Sorgt mit dem obigen dafür, dass der Code nur 1 mal ausgeführt wird.
    (*
    Man bedenke, jedesmal wenn der Renderingcontext neu erstellt wird, müssen sämtliche Graphiken neu Geladen werden.
    Bei Nutzung der TOpenGLGraphikengine, bedeutet dies, das hier ein clear durchgeführt werden mus !!
    *)
{$IFDEF LEGACYMODE}
    glenable(GL_TEXTURE_2D); // Texturen
{$ENDIF}
{$IFNDEF LEGACYMODE}
    If Not Assigned(glCreateShader) Then Begin
      // On Windows it seems that you need to "reload" the core functions for proper function
      ReadExtensions;
      ReadImplementationProperties;
      RegisterLegacyCheckerCallback(@OnOpenGLLegacyCall);
      // if still not available, then halt
      If Not Assigned(glCreateShader) Then Begin
        showmessage('glCreateShader not available, use legacy mode..');
        halt;
      End;
    End;
    OpenGL_GraphikEngine_InitializeShaderSystem;
{$ENDIF}
    // Der Anwendung erlauben zu Rendern.
    Initialized := True;
{$IFNDEF LEGACYMODE}
    ReActivateKHRDebug; // Reenable KHRDebug
{$ENDIF}
    OpenGLControl1Resize(Nil);
    D_DoomMain(); // Initialisiert die Gesamte Spiel Engine
{$IFDEF SHOW_RENDERTIME_IN_MS}
    Create_ASCII_Font();
{$ENDIF}
  End;
  Form1.Invalidate;
End;

Procedure TForm1.OpenGLControl1Paint(Sender: TObject);
{$IFDEF CALC_TICKS_PER_SECOND}
Const
  Counter1s: QWord = 0;
Var
  aTime: QWord;
{$ENDIF}
{$IFDEF SHOW_RENDERTIME_IN_MS}
Const
  MaxRenderTime: integer = 0;
  Counter10s: QWord = 0;
Var
  TimePerFrame: QWord;
{$ENDIF}
Var
  SkipSwapBuffers: Boolean;
Begin
  If Not Initialized Then Exit;
  // Render Szene
  glClearColor(0.0, 0.0, 0.0, 0.0);
  glClear(GL_COLOR_BUFFER_BIT Or GL_DEPTH_BUFFER_BIT);
{$IFDEF LEGACYMODE}
  glLoadIdentity();
{$ENDIF}
  go2d(OpenGLControl1.Width, OpenGLControl1.Height);
{$IFDEF SHOW_RENDERTIME_IN_MS}
  TimePerFrame := GetTickCount64;
  // Reset Max RenderTime Value every 10s
  If Counter10s = 0 Then Counter10s := TimePerFrame;
  If TimePerFrame - Counter10s > 10000 Then Begin
    Counter10s := TimePerFrame;
    MaxRenderTime := 0;
  End;
{$ENDIF}
  (*
   * Das Spiel läuft auf 35 Ticks pro Sekunde Normiert
   * -> Also Rendert es nicht immer, wenn es nicht rendert darf der
   *    Buffer nicht geswapped werden, sonst flackert alles, weil er oben schon
   *    gelöscht wurde..
   *)
  SkipSwapBuffers := D_DoomLoop();
{$IFDEF SHOW_RENDERTIME_IN_MS}
  TimePerFrame := GetTickCount64 - TimePerFrame;
  If TimePerFrame > MaxRenderTime Then MaxRenderTime := TimePerFrame;
  glBindTexture(GL_TEXTURE_2D, 0);
  (*
   * Das Spiel erwartet alle 35 ms gerendert zu werden
   * Der Aktuelle Rendertimer steht auf 17ms -> Also alles gut
   * Interessant wird es wenn MaxRenderTime > 35ms / 17ms wird !
   *)
  OpenGL_ASCII_Font.Textout(1, 1, format('%d' + LineEnding + '%d', [TimePerFrame, MaxRenderTime]));
{$ENDIF}
  If SkipSwapBuffers Then Begin
    // The game did not create a frame, so we repeat the last frame, otherwise we get a flickering in GTK3
    I_FinishUpdate;
  End;
  exit2d;
  // GTK3 presents after OnPaint; SwapBuffers there would queue another render.
{$IFNDEF LCLGTK3}
  OpenGLControl1.SwapBuffers;
{$ENDIF}
{$IFDEF CALC_TICKS_PER_SECOND}
  aTime := GetTickCount64;
  If Counter1s = 0 Then Counter1s := aTime;
  If aTime - Counter1s >= 1000 Then Begin
    caption := Format('%0.1f', [TicksPerSecond * 1000 / (aTime - Counter1s)]);
    TicksPerSecond := 0;
    Counter1s := aTime;
  End;
{$ENDIF}
End;

Procedure TForm1.OpenGLControl1Resize(Sender: TObject);
Begin
  If Initialized Then Begin
{$IFDEF LEGACYMODE}
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glViewport(0, 0, OpenGLControl1.Width, OpenGLControl1.Height);
    gluPerspective(45.0, OpenGLControl1.Width / OpenGLControl1.Height, 0.1, 100.0);
    glMatrixMode(GL_MODELVIEW);
{$ELSE}
    If OpenGLControl1.MakeCurrent Then
      glViewport(0, 0, OpenGLControl1.Width, OpenGLControl1.Height);
    OpenGLControl1.Invalidate;
{$ENDIF}
  End;
  OpenGLControlWidth := OpenGLControl1.Width;
  OpenGLControlHeight := OpenGLControl1.Height;
End;

Procedure TForm1.FormCreate(Sender: TObject);
Var
  i: Integer;
Begin
  ClearKeyBuffer(fCTRLBuffer);
  ClearKeyBuffer(fShiftBuffer);
  FillChar(fKeyIsDown, sizeof(fKeyIsDown), 0);
  Application.AddOnDeactivateHandler(@ApplicationDeactivate);
  ClientWidth := Scale96ToScreen(ORIGWIDTH * 2);
  ClientHeight := Scale96ToScreen(ORIGHEIGHT * 2);
  Constraints.MinWidth := ORIGWIDTH;
  Constraints.MinHeight := ORIGHEIGHT;
  //  width := 852; // TODO: Debug to be removed
  //  height := ;

    // Init dglOpenGL.pas , Teil 1
  If Not InitOpenGl Then Begin
    showmessage('Error, could not init dglOpenGL.pas');
    Halt;
  End;
  (*
  60 - FPS entsprechen
  0.01666666 ms
  Ist Interval auf 16 hängt das gesamte system, bei 17 nicht.
  Generell sollte die Interval Zahl also dynamisch zum Rechenaufwand, mindestens aber immer 17 sein.
  *)
  Timer1.Interval := 17; // WTF: warum ist das nicht 35 ?
{$IFNDEF LEGACYMODE}
  OpenGLControl1.AutoResizeViewport := True; // This is crucial for GTK3, don't know why, but without it the demo does not work
  OpenGLControl1.DebugContext := True; // Required so the GL driver actually generates KHR_debug messages
{$ENDIF}
  OpenGLControl1.Align := alClient;

  // -----  i_main.c
  myargc := ParamCount + 1; // argc counts the program name, ParamCount does not
  setlength(myargv, myargc);
  For i := 0 To myargc - 1 Do Begin
    myargv[i] := ParamStr(i);
  End;

  // [crispy] Print date and time in the Load/Save Game menus in the current locale
  // setlocale(LC_TIME, "");

    //!
    // Print the program version and exit.
    //
//    if (M_ParmExists("-version") || M_ParmExists("--version")) {
//        puts(PACKAGE_STRING);
//        exit(0);
//    }


//        char buf[16];
//        SDL_version version;
//        SDL_GetVersion(&version);
//        M_snprintf(buf, sizeof(buf), "%d.%d.%d", version.major, version.minor, version.patch);
//        crispy->sdlversion = M_StringDuplicate(buf);
//        crispy->platform = SDL_GetPlatform();

{$IFDEF Windows}
  // compose a proper command line from loose file paths passed as arguments
  // to allow for loading WADs and DEHACKED patches by drag-and-drop
//  M_AddLooseFiles();
{$ENDIF}

  M_FindResponseFile();
  M_SetExeDir();

  //  #ifdef SDL_HINT_NO_SIGNAL_HANDLERS
  //  SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
  //  #endif

  // start doom

  //  D_DoomMain (); --> Wird in MakeCurrent gemacht.
End;

Procedure TForm1.FormCloseQuery(Sender: TObject; Var CanClose: Boolean);
Begin
  Initialized := false;
End;

Procedure TForm1.FormDestroy(Sender: TObject);
Begin
  Application.RemoveOnDeactivateHandler(@ApplicationDeactivate);
{$IFNDEF LEGACYMODE}
  If OpenGLControl1.MakeCurrent Then Begin
    OpenGL_GraphikEngine_FinalizeShaderSystem;
  End;
{$ENDIF}
End;

Procedure TForm1.OpenGLControl1KeyDown(Sender: TObject; Var Key: Word;
  Shift: TShiftState);
Var
  ev: event_t;
Begin
  // See d_event.pas for descriptions
  ev := GetTypedEmptyEvent(ev_keydown);
  CheckKeyDown(key, fCTRLBuffer, vk_Control, VK_LCONTROL, VK_RCONTROL);
  CheckKeyDown(key, fShiftBuffer, VK_SHIFT, VK_LSHIFT, VK_RSHIFT);
  If key = 235 Then key := VK_RMENU; // Auf Linux scheint the Rechte ALT Taste nen komplett anderen wert zu haben ..
  // Siehe i_input.c I_HandleKeyboardEvent
  ev.data1 := Key; // doomkeys.h is made to be equal to lcl
  ev.data2 := Key; // TODO: muss noch richtig gemacht werden ?
  ev.data3 := Key; // TODO: muss noch richtig gemacht werden ?
  If Key <= high(fKeyIsDown) Then fKeyIsDown[Key] := true;
  D_PostEvent(ev);
End;

Procedure TForm1.OpenGLControl1KeyUp(Sender: TObject; Var Key: Word;
  Shift: TShiftState);
Var
  ev: event_t;
Begin
  // See d_event.pas for descriptions
  ev := GetTypedEmptyEvent(ev_keyup);
  CheckKeyUp(key, fCTRLBuffer, vk_Control, VK_LCONTROL, VK_RCONTROL);
  CheckKeyUp(key, fShiftBuffer, VK_SHIFT, VK_LSHIFT, VK_RSHIFT);
  If key = 235 Then key := VK_RMENU; // Auf Linux scheint the Rechte ALT Taste nen komplett anderen wert zu haben ..
  // Siehe i_input.c I_HandleKeyboardEvent
  ev.data1 := Key; // doomkeys.h is made to be equal to lcl
  If Key <= high(fKeyIsDown) Then fKeyIsDown[Key] := false;
  D_PostEvent(ev);
End;

(*
 * Verliert die Anwendung den Fokus (z.B. Alt + Tab), kommt das KeyUp der gedrückten Tasten
 * nie an und der Spieler läuft / schießt weiter. SDL sendet die KeyUp's in dem Fall selbst, die LCL nicht.
 *)

Procedure TForm1.ApplicationDeactivate(Sender: TObject);
Var
  i: Integer;
  ev: event_t;
Begin
  For i := 0 To high(fKeyIsDown) Do Begin
    If fKeyIsDown[i] Then Begin
      fKeyIsDown[i] := false;
      ev := GetTypedEmptyEvent(ev_keyup);
      ev.data1 := i;
      D_PostEvent(ev);
    End;
  End;
  ClearKeyBuffer(fCTRLBuffer);
  ClearKeyBuffer(fShiftBuffer);
End;

Procedure TForm1.Timer1Timer(Sender: TObject);
{$IFDEF DebuggMode}
Var
  i: Cardinal;
  p: Pchar;
{$ENDIF}
Begin
  If Initialized Then Begin
    OpenGLControl1.Invalidate;
{$IFDEF DebuggMode}
    i := glGetError();
    If i <> 0 Then Begin
      Timer1.Enabled := false;
      p := gluErrorString(i);
      showmessage('OpenGL Error (' + inttostr(i) + ') occured.' + LineEnding + LineEnding +
        'OpenGL Message : "' + p + '"' + LineEnding + LineEnding +
        'Applikation will be terminated.');
      close;
    End;
{$ENDIF}
  End;
End;

Procedure TForm1.ClearKeyBuffer(Var Buf: TKeyBuffer);
Var
  i: Integer;
Begin
  For i := low(buf) To high(buf) Do Begin
    buf[i] := false;
  End;
End;

Procedure TForm1.CheckKeyDown(Var Key: Word; Var buf: TKeyBuffer; BothKey,
  Index0Key, Index1Key: Word);
Begin
  If key = BothKey Then Begin
    If GetKeyState(Index1Key) <> 0 Then Begin
      buf[1] := true;
      key := Index1Key;
    End
    Else Begin
      buf[0] := true;
      key := Index0Key;
    End;
  End;
End;

Procedure TForm1.CheckKeyUp(Var Key: Word; Var buf: TKeyBuffer; BothKey,
  Index0Key, Index1Key: Word);
Begin
  If key = BothKey Then Begin
    // Nur eine Taste ist gedrückt, dann muss es die jeweils andere sein !
    If Not buf[1] Then Begin
      buf[0] := false;
      key := Index0Key;
      exit;
    End;
    If Not buf[0] Then Begin
      buf[1] := false;
      key := Index1Key;
      exit;
    End;
    // Beide Tasten waren gedrückt, welche ist nun Los gelassen worden ?
    If GetKeyState(Index1Key) <> 0 Then Begin
      buf[0] := false;
      key := Index0Key;
    End
    Else Begin
      buf[1] := false;
      key := Index1Key;
    End;
  End;
End;

End.

