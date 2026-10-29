# Beni Tracker

**Extensions** `.pis` (case-insensitive)
**Chip** OPL2, nine melodic channels
**Module** `src/formats/pis.zig`

A Beni Tracker pattern holds one channel. Each position in the order list
selects nine patterns, so a composer can change a melody and reuse the
accompaniment. The file stores each pattern and instrument once, under the
number it had in the editor. The [playlist](../../playlists/pis.m3u)
contains 21 version 1.3 songs and seven version 1.8 songs by The Hardliner.

The [format description](https://modland.com/pub/documents/format_documentation/Beni%20Tracker%20v1.8%20%28.pis%29.txt)
gives the layout. The [Beni Tracker archive](https://adplug.github.io/library/entry/BeniTracker.html)
includes the version 1.3 editor and the version 1.8 player. Their playback
routines differ in the timing of slides and arpeggios and in how they set
operator levels.

## Identification

The three counts at the start give the exact length of the data.
Version 1.3 ends there. Version 1.8 adds the four ASCII bytes `B.J.`.
The two versions have no other signature, so removing that mark from a
version 1.8 file makes it read as version 1.3.

## File layout

| Bytes | Field |
|------:|-------|
| 1 | Order count `L`, 1 to 255 |
| 1 | Pattern count `P`, 1 to 204 |
| 1 | Instrument count `I`, 0 to 31 |
| `P` | Pattern numbers, 0 to 203 |
| `I` | Instrument numbers, 1 to 31 |
| `9 × L` | Order list, one pattern number per channel |
| `192 × P` | Patterns in map order, each with 64 rows of three bytes |
| `11 × I` | Instruments in map order |
| 0 or 4 | Version mark |

## Decoding

Read a cell as a 24-bit big-endian integer.

| Bits | Field |
|-----:|-------|
| 23 to 20 | Note, 0 for C through 11 for B, 12 for no note |
| 19 to 17 | Octave |
| 16 to 12 | Instrument, 0 to keep the current one |
| 11 to 8 | Command |
| 7 to 0 | Parameter |

An instrument gives five pairs of operator registers. Each pair holds the
modulator byte followed by the carrier byte. The pairs go to `0x20`, `0x40`,
`0x60`, `0x80` and `0xE0` plus the operator offsets. The last byte holds
feedback and connection for `0xC0` plus the channel number.

## Timing

The clock runs at 50 Hz. A row starts with six ticks until a speed command
changes it. The new speed applies to the row that contains the command.
The player carries any fractional audio frame into the next tick.

The first tick reads the nine cells in channel order. A jump and a break
on the same row supply the destination order and row respectively. Either
takes precedence over a pattern repeat. A repeat stays within the current
order position. A backward jump, a jump to the same row, or the end of the
order list marks a song boundary after the last tick of the row. A stop
marks it at once. Single-file playback repeats. The player measures the
duration by stepping a second instance to its first boundary.

## Playback

Initialization enables waveform selection with `0x01 = 0x20`. A note with
an instrument keys the channel off before sounding the note. A note alone
also keys it off in version 1.3. Version 1.8 changes the pitch in place.
A tone portamento supplies a destination without striking a new note.

The octave selects the OPL block. The note selects an F-number.

```text
C    C#   D    D#   E    F    F#   G    G#   A    A#   B
343  363  385  408  432  458  485  514  544  577  611  647
```

Command digits and parameters are hexadecimal.

| Command | Action |
|---------|--------|
| `000` | No effect |
| `0xy` | Cycle through the note and the notes `x` and `y` semitones above it |
| `1xx`, `2xx` | Add or subtract `xx` from the F-number |
| `3xx` | Move toward the destination pitch in steps of `xx` |
| `Bxx` | Jump to order position `xx` |
| `Cxx` | Set the volume of both operators |
| `Dxx` | Start the next position at row `xx` |
| `E60`, `E6x` | Mark the first row of a passage, then repeat it `x` times |
| `EAx`, `EBx` | Raise or lower the volume once by `x` |
| `Fxx` | Set ticks per row, with `F00` for stop |

Version 1.3 slides once on the first tick of a row and advances the
arpeggio on every tick. Version 1.8 advances both on the remaining ticks
only. In version 1.8 a volume command leaves the previous pitch effect
running. The F-number stays within the ten bits available on the chip.
For example, a downward slide in `ACTION.PIS` reaches zero near the end of
the song. [AdPlug](https://github.com/adplug/adplug/blob/master/src/pis.cpp)
lets the number go negative there, which also changes the octave bits.

For an instrument level `l` and volume `v`, the player subtracts
`floor(v × (64 - l) / 64)` from 64. Version 1.3 limits `v` to 2 through 64.
Version 1.8 uses 0 through 63 for `Cxx` and subtracts from 62 for this
command. The result stays within six bits and preserves key scaling.
A new note with an instrument restores the normal volume unless it also
sets a volume. On a repeated instrument, version 1.8 uses 62 for this
restoration after a reduction.

The tracker shows the nine columns side by side and lists the original
pattern numbers for each order position. The instrument bank preserves
gaps in the numbering. The playhead gives the order, row, speed and last
instrument. Live channel state shows the note, instrument, effect, key
state and both operator levels.

## Metadata

There are no title, author or instrument names. The file name supplies the
display title.

## Errors

| Condition | Result |
|-----------|--------|
| Missing or out-of-range counts, wrong length or invalid version mark | Decline (`null`) |
| Duplicate or out-of-range number in either map | `InvalidPis` |
| Reference to a missing pattern or instrument | `InvalidPis` |
| Note above 12, jump past the order list or break past row 63 | `InvalidPis` |

Unrecognized commands appear in the tracker and have no effect.
