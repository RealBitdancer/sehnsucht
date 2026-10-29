# FM-Kingtracker

**Extensions** `.fmk`
**Chip** OPL2 or OPL3
**Module** `src/formats/fmk.zig`

FM-Kingtracker was a DOS tracker. A module contains the order list,
patterns, instruments and a map from tracks to OPL channels. Two tracks
can share a four-operator voice. Each supplies its own instrument.
The [playlist](../../playlists/fmk.m3u) contains seven OPL3 songs.

The [FM-Kingtracker 1.06f archive](https://adplug.github.io/library/files/FMKingtracker106f.zip)
includes the file layout in `FMKTECH.TXT` and the editor manual in
`FMKING.TXT`. The [AdPlug player](https://github.com/adplug/adplug/blob/master/src/fmk.cpp)
provides a reference for the pitch table and vibrato.

## Identification

The first four bytes must be `FMK!`. Byte 60 must be `F4` hex. Type 1
stores 20 tracks and type 2 stores 18. Their headers are 102 and 100
bytes respectively.

## File layout

Offsets are decimal. Integers are little-endian. File pointers count
bytes from the beginning of the module.

| Offset | Size | Field |
| ---: | ---: | --- |
| 0 | 4 | `FMK!` |
| 4 | 28 | Title |
| 32 | 28 | Composer |
| 60 | 1 | Check byte |
| 61 | 1 | File type |
| 62 | 1 | Stereo, OPL3, rhythm, deep tremolo and deep vibrato in bits 0 through 4 |
| 63 | 1 | Ticks per second |
| 64 | 1 | Initial ticks per row |
| 65 | 9 | Reserved |
| 74 | 1 | Order count, 1 to 255 |
| 75 | 1 | Instrument count, 0 to 99 |
| 76 | 1 | Pattern count, 1 to 64 |
| 77 | 5 | Four stereo positions per byte, low pair first |
| 82 | 20 or 18 | One channel assignment per track |

The order list follows the header. Each byte selects a pattern, starting
at 0. A 16-bit message pointer follows. The remaining tables contain one
16-bit pointer per instrument and one 32-bit pointer per pattern. A zero
pointer marks an absent record. An order that selects an absent pattern
ends the song, as does an order byte of `FF` hex.

### Instruments

An instrument occupies 50 bytes. The first 12 hold a DOS filename and
the next 27 hold the instrument name. Five pairs of bytes give the
modulator and carrier settings for OPL register groups `20`, `40`, `60`,
`80` and `E0` hex, in that order. The last byte holds the connection
and feedback. The player supplies the stereo bits separately.

## Decoding

A pattern starts with the 16-bit length of the packed data that follows.
Each of its 64 rows ends with a zero byte. In any other leading byte the
low five bits select a track, starting at 1. The remaining bits tell the
reader which fields follow, in this order.

| Bit | Fields |
| ---: | --- |
| 5 | Note and instrument, one byte each |
| 6 | Attenuation, 0 to 63 |
| 7 | Command and parameter, one byte each |

The high nibble of a note gives the octave, 0 to 7. The low nibble gives
the semitone, 1 for C through 12 for B. A note of `FE` hex cuts the
sound. Zero and `FF` leave the note alone. Instrument numbers start at 1.
Zero and `FF` keep the current instrument.

The volume column adds attenuation to both operators. A value of zero
leaves them at the instrument levels. The sum stops at 63. The separate
volume commands `T` and `U` count in the other direction. A value of 63
sets the operator to full volume until the next volume change.

### Commands

Commands use the letter's position in the alphabet, with 1 for `A`.
Parameters are hexadecimal. Each track remembers the last nonzero
parameter for slides, portamento, vibrato, retriggers, arpeggio and
tremolo. These commands share that memory. For example, `F00` after
`E02` reverses the slide and keeps its speed.

| Command | Action |
| --- | --- |
| `Axx` | Set ticks per row, starting with this row. Zero keeps the current speed |
| `Bxx` | Jump to order `xx` after this row |
| `Cxy`, `Mxy` | Change parameter `x` of the carrier or modulator to `y` |
| `D0y`, `Dx0` | Lower or raise volume every fifth tick, starting on tick 0 |
| `DFy`, `DxF` | Lower or raise volume once on this row |
| `Exx`, `Fxx` | Slide pitch down or up each tick. An `F` in either nibble selects a fine slide once per row |
| `Gxx` | Slide toward the new note without restarting the envelope |
| `Hxy`, `Rxy` | Vibrato or tremolo at speed `x` and depth `y` |
| `Ixx` | Retrigger every `xx` ticks |
| `Jxy` | Cycle through the note and the pitches `x` and `y` semitones above it |
| `N0x` | Select the vibrato and tremolo waveform |
| `Pxx` | Start the next order at row `xx`. A simultaneous `B` selects the order |
| `S0x` | Select left, both or right with 1, 2 or 3 |
| `Txx`, `Uxx` | Set modulator or carrier volume |

For `C` and `M`, parameters 1 through 8 select multiplier, key scaling
level, attack, decay, sustain, release, waveform and feedback. The edits
last until another instrument takes their place. For `N`, values 1 through
5 select sine, falling ramp, square, absolute sine and pulse sine.

## Timing

A zero tick rate selects 50 Hz. A zero initial speed selects six ticks
per row. The player carries fractional sample frames into the next tick.
It measures the song by following the same speed changes, jumps and
breaks as playback. The first return to an order and row already played
ends the measured interval. The jump keeps the current instruments and
voices. A repeat at the end of the order list starts with fresh voices.

## Playback

The high five bits of a channel assignment give the OPL channel, numbered
from 1. Channel 0 or 21 leaves the track unused. In the low three bits,
0 means melodic, 1 through 5 mean hi-hat, cymbal, tom, snare and bass
drum, 6 means four-operator and 7 means unused. The five percussion
tracks use separate key bits on three shared OPL channels.

Four-operator channels 1, 2 and 3 pair with 4, 5 and 6. The second bank
uses the same arrangement. The lower channel controls pitch and key.
Both tracks can change their own operators, levels and stereo position.
The initial stereo codes are 0 for left, 1 for both and 2 for right.

The tracker shows the pattern, order list, instrument bank and active
tracks. The track order on screen follows the file. In `Carpet`, for
example, track 10 supplies the second half of the voice played on track 11.

## Metadata

The player reads the title, composer and instrument names as DOS code
page 437. An unnamed instrument uses its DOS filename. The optional
message begins with a line count of at most 24. Each line takes 20 bytes.
The loader checks the message length and skips the text.

## Errors

The loader declines files without the signature. A bad header, an
incomplete table or pattern, an impossible track assignment, an unpaired
four-operator track or an invalid note, instrument or jump gives
`InvalidFmk`.

`Cruisin' Mah '95 Pimpmobile` ends its order list with patterns 39 and 40.
The file contains patterns 0 through 38. The player stops at the last
available pattern when two or more missing entries continue the numbering
to the end of the list. A missing pattern in the middle is an error.
