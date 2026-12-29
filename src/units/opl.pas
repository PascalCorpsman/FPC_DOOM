Unit opl;

{$MODE ObjFPC}{$H+}

(*
 * Port of the OPL library of Crispy Doom (opl/opl.c, opl/opl_queue.c and
 * opl/opl_sdl.c), Copyright(C) 2009 Simon Howard
 *
 * What is different to the C version:
 * - there is only one driver, the emulated chip, therefore nothing needs to be
 *   detected and there are no I/O ports and no chip timers.
 * - this unit does not know anything about the sound output. The output calls
 *   OPL_FillBuffer, see opl_bass.pas
 * - in C there are 2 mutexes, here is only one lock around everything. It is
 *   provided by the sound output (OPL_SetLockFunc).
 *)

// OPL_FillBuffer is called in a thread that was not created by FPC
{$R-}{$Q-}{$S-}

Interface

Type
  opl_callback_t = Procedure(data: Pointer);
  opl_lock_func_t = Procedure(lock: Boolean);

Const
  OPL_NUM_OPERATORS = 21;
  OPL_NUM_VOICES = 9;

  OPL_REG_WAVEFORM_ENABLE = $01;
  OPL_REG_TIMER1 = $02;
  OPL_REG_TIMER2 = $03;
  OPL_REG_TIMER_CTRL = $04;
  OPL_REG_FM_MODE = $08;
  OPL_REG_NEW = $105;

  // Operator registers (21 of each):

  OPL_REGS_TREMOLO = $20;
  OPL_REGS_LEVEL = $40;
  OPL_REGS_ATTACK = $60;
  OPL_REGS_SUSTAIN = $80;
  OPL_REGS_WAVEFORM = $E0;

  // Voice registers (9 of each):

  OPL_REGS_FREQ_1 = $A0;
  OPL_REGS_FREQ_2 = $B0;
  OPL_REGS_FEEDBACK = $C0;

  // Times

  OPL_SECOND = 1000 * 1000;

  // Initialize the OPL subsystem.
Procedure OPL_Init(samplerate: Integer);

// Write to an OPL register.
Procedure OPL_WriteRegister(reg: Integer; value: Integer);

// Initialize all registers, performed on startup.
Procedure OPL_InitRegisters(opl3: Boolean);

// Set a timer callback.  After the specified number of microseconds
// have elapsed, the callback will be invoked.
Procedure OPL_SetCallback(us: UInt64; callback: opl_callback_t; data: Pointer);

// Adjust callback times by the specified factor. For example, a value of
// 0.5 will halve all remaining times.
Procedure OPL_AdjustCallbacks(factor: Single);

// Clear all OPL callbacks that have been set.
Procedure OPL_ClearCallbacks();

// Pause the OPL callbacks.
Procedure OPL_SetPaused(paused: Boolean);

// Between OPL_Lock and OPL_Unlock, OPL_FillBuffer is not running (and so no
// callback is invoked). Do not nest.
Procedure OPL_Lock();
Procedure OPL_Unlock();
Procedure OPL_SetLockFunc(func: opl_lock_func_t);

// Generate the next samples (16 bit signed, stereo) and invoke the callbacks.
Procedure OPL_FillBuffer(buffer: PInt16; buffer_samples: Integer);

Implementation

Uses
  opl3;

Const
  MAX_OPL_QUEUE = 64;

Type
  opl_queue_entry_t = Record
    callback: opl_callback_t;
    data: Pointer;
    time: UInt64;
  End;

Var
  // Queue of callbacks waiting to be invoked. This is a heap.
  entries: Array[0..MAX_OPL_QUEUE - 1] Of opl_queue_entry_t;
  num_entries: Integer = 0;

  // Current time, in us since startup:
  current_time: UInt64 = 0;

  // If true, playback is currently paused.
  opl_paused: Boolean = false;

  // Time offset (in us) due to the fact that callbacks
  // were previously paused.
  pause_offset: UInt64 = 0;

  // OPL software emulator structure.
  opl_chip: opl3_chip;

  mixing_freq: Integer = 44100;
  lock_func: opl_lock_func_t = Nil;

  //
  // opl_queue.c
  //

Procedure OPL_Queue_Push(callback: opl_callback_t; data: Pointer; time: UInt64);
Var
  entry_id, parent_id: Integer;
Begin
  If (num_entries >= MAX_OPL_QUEUE) Then Begin
    exit; // Exceeded maximum callbacks
  End;

  // Add to last queue entry.

  entry_id := num_entries;
  inc(num_entries);

  // Shift existing entries down in the heap.

  While (entry_id > 0) Do Begin
    parent_id := (entry_id - 1) Div 2;

    // Is the heap condition satisfied?

    If (time >= entries[parent_id].time) Then Begin
      break;
    End;

    // Move the existing entry down in the heap.

    entries[entry_id] := entries[parent_id];

    // Advance to the parent.

    entry_id := parent_id;
  End;

  // Insert new callback data.

  entries[entry_id].callback := callback;
  entries[entry_id].data := data;
  entries[entry_id].time := time;
End;

Function OPL_Queue_Pop(Out callback: opl_callback_t; Out data: Pointer): Boolean;
Var
  entry: opl_queue_entry_t;
  child1, child2, i, next_i: Integer;
Begin
  callback := Nil;
  data := Nil;
  result := false;

  // Empty?

  If (num_entries <= 0) Then Begin
    exit;
  End;

  // Store the result:

  callback := entries[0].callback;
  data := entries[0].data;

  // Decrease the heap size, and keep the last entry in
  // the heap, which must now be percolated down from the top.

  dec(num_entries);
  entry := entries[num_entries];

  // Percolate down.

  i := 0;

  While true Do Begin
    child1 := i * 2 + 1;
    child2 := i * 2 + 2;

    If (child1 < num_entries) And (entries[child1].time < entry.time) Then Begin
      // Left child is less than entry.
      // Use the minimum of left and right children.

      If (child2 < num_entries) And (entries[child2].time < entries[child1].time) Then Begin
        next_i := child2;
      End
      Else Begin
        next_i := child1;
      End;
    End
    Else If (child2 < num_entries) And (entries[child2].time < entry.time) Then Begin
      // Right child is less than entry.  Go down the right side.

      next_i := child2;
    End
    Else Begin
      // Finished percolating.
      break;
    End;

    // Percolate the next value up and advance.

    entries[i] := entries[next_i];
    i := next_i;
  End;

  // Store the old last-entry at its new position.

  entries[i] := entry;

  result := true;
End;

//
// opl_sdl.c
//

// Advance time by the specified number of samples, invoking any
// callback functions as appropriate.

Procedure AdvanceTime(nsamples: Integer);
Var
  callback: opl_callback_t;
  callback_data: Pointer;
  us: UInt64;
Begin
  // Advance time.

  us := (UInt64(nsamples) * OPL_SECOND) Div UInt64(mixing_freq);
  current_time := current_time + us;

  If (opl_paused) Then Begin
    pause_offset := pause_offset + us;
  End;

  // Are there callbacks to invoke now?  Keep invoking them
  // until there are no more left.

  While (num_entries > 0) And (current_time >= entries[0].time + pause_offset) Do Begin
    // Pop the callback from the queue to invoke it.

    If (Not OPL_Queue_Pop(callback, callback_data)) Then Begin
      break;
    End;

    callback(callback_data);
  End;
End;

Procedure OPL_FillBuffer(buffer: PInt16; buffer_samples: Integer);
Var
  filled: Integer;
  next_callback_time, nsamples: UInt64;
Begin
  // Repeatedly call the OPL emulator update function until the buffer is
  // full.
  filled := 0;

  While (filled < buffer_samples) Do Begin
    // Work out the time until the next callback waiting in
    // the callback queue must be invoked.  We can then fill the
    // buffer with this many samples.

    If (opl_paused) Or (num_entries = 0) Then Begin
      nsamples := buffer_samples - filled;
    End
    Else Begin
      next_callback_time := entries[0].time + pause_offset;

      nsamples := (next_callback_time - current_time) * UInt64(mixing_freq);
      nsamples := (nsamples + OPL_SECOND - 1) Div OPL_SECOND;

      If (nsamples > UInt64(buffer_samples - filled)) Then Begin
        nsamples := buffer_samples - filled;
      End;
    End;

    // Add emulator output to buffer.

    OPL3_GenerateStream(@opl_chip, @buffer[filled * 2], nsamples);
    filled := filled + Integer(nsamples);

    // Invoke callbacks for this point in time.

    AdvanceTime(nsamples);
  End;
End;

Procedure OPL_SetCallback(us: UInt64; callback: opl_callback_t; data: Pointer);
Begin
  OPL_Queue_Push(callback, data, current_time - pause_offset + us);
End;

Procedure OPL_ClearCallbacks();
Begin
  num_entries := 0;
End;

Procedure OPL_AdjustCallbacks(factor: Single);
Var
  offset: Int64;
  i: Integer;
Begin
  For i := 0 To num_entries - 1 Do Begin
    offset := Int64(entries[i].time - current_time);
    entries[i].time := current_time + UInt64(trunc(Single(offset / factor)));
  End;
End;

Procedure OPL_SetPaused(paused: Boolean);
Begin
  opl_paused := paused;
End;

Procedure OPL_SetLockFunc(func: opl_lock_func_t);
Begin
  lock_func := func;
End;

Procedure OPL_Lock();
Begin
  If assigned(lock_func) Then lock_func(true);
End;

Procedure OPL_Unlock();
Begin
  If assigned(lock_func) Then lock_func(false);
End;

//
// opl.c
//

Procedure OPL_Init(samplerate: Integer);
Begin
  num_entries := 0;
  current_time := 0;
  opl_paused := false;
  pause_offset := 0;
  mixing_freq := samplerate;
  OPL3_Reset(@opl_chip, samplerate);
End;

Procedure OPL_WriteRegister(reg: Integer; value: Integer);
Begin
  // The timers of the chip are not emulated, nobody needs them.
  If (reg = OPL_REG_TIMER1) Or (reg = OPL_REG_TIMER2) Or (reg = OPL_REG_TIMER_CTRL) Then exit;

  OPL3_WriteRegBuffered(@opl_chip, reg, UInt8(value));
End;

Procedure OPL_InitRegisters(opl3: Boolean);
Var
  r: Integer;
Begin
  // Initialize level registers

  For r := OPL_REGS_LEVEL To OPL_REGS_LEVEL + OPL_NUM_OPERATORS Do Begin
    OPL_WriteRegister(r, $3F);
  End;

  // Initialize other registers
  // These two loops write to registers that actually don't exist,
  // but this is what Doom does ...
  // Similarly, the <= is also intenational.

  For r := OPL_REGS_ATTACK To OPL_REGS_WAVEFORM + OPL_NUM_OPERATORS Do Begin
    OPL_WriteRegister(r, $00);
  End;

  // More registers ...

  For r := 1 To OPL_REGS_LEVEL - 1 Do Begin
    OPL_WriteRegister(r, $00);
  End;

  // Re-initialize the low registers:

  // Reset both timers and enable interrupts:
  OPL_WriteRegister(OPL_REG_TIMER_CTRL, $60);
  OPL_WriteRegister(OPL_REG_TIMER_CTRL, $80);

  // "Allow FM chips to control the waveform of each operator":
  OPL_WriteRegister(OPL_REG_WAVEFORM_ENABLE, $20);

  If (opl3) Then Begin
    OPL_WriteRegister(OPL_REG_NEW, $01);

    // Initialize level registers

    For r := OPL_REGS_LEVEL To OPL_REGS_LEVEL + OPL_NUM_OPERATORS Do Begin
      OPL_WriteRegister(r Or $100, $3F);
    End;

    // Initialize other registers
    // These two loops write to registers that actually don't exist,
    // but this is what Doom does ...
    // Similarly, the <= is also intenational.

    For r := OPL_REGS_ATTACK To OPL_REGS_WAVEFORM + OPL_NUM_OPERATORS Do Begin
      OPL_WriteRegister(r Or $100, $00);
    End;

    // More registers ...

    For r := 1 To OPL_REGS_LEVEL - 1 Do Begin
      OPL_WriteRegister(r Or $100, $00);
    End;
  End;

  // Keyboard split point on (?)
  OPL_WriteRegister(OPL_REG_FM_MODE, $40);

  If (opl3) Then Begin
    OPL_WriteRegister(OPL_REG_NEW, $01);
  End;
End;

End.
