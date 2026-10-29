# HERAD

**Extensions** `.sdb`, `.agd`, `.ha2`, `.hsq`, `.sqz`, `.sqx`
**Chip** OPL2 or OPL3 (AdLib Gold)
**Module** `src/formats/herad.zig`

Cryo used HERAD for the DOS versions of Dune, KGB and MegaRace. Each
track drives one FM channel. The instruments follow the tracks in the
same file. A song needs no companion bank.

The [VGMPF HERAD article](https://www.vgmpf.com/Wiki/index.php/HERAD)
describes the DOS formats. The
[AdPlug player](https://github.com/adplug/adplug/blob/master/src/herad.cpp)
provides a reference for the pitch tables and instrument effects.

## Identification

The loader checks the bytes for compression first. An HSQ header gives
the packed and unpacked sizes. Its six bytes add up to `AB` modulo 256.
Dune's `.sqz` files use the same format. SQX stores a permutation of the
three commands and a bit count for long copies. Both formats can copy
from the bytes they are still writing. The loader checks each copy
against the start and end of the output buffer.

## File layout

The unpacked header has little-endian words.

| Offset | Meaning |
| --- | --- |
| 0 | Absolute offset of the instrument bank |
| 2 | 21 track offsets measured from byte 2, with zero for unused entries |
| 44 | First measure to repeat |
| 46 | First measure after the repeat |
| 48 | Number of passes |
| 50 | Timer intervals per tick in 8.8 fixed point |

A first track offset of 50 selects nine OPL2 channels. A value of 82
leaves room for 32 AdLib Gold settings and selects 18 OPL3 channels.
The player applies OPL3 panning and waveforms. It skips the Gold mixer
and surround settings. The loader declines songs without an FM bank,
including the MT-32 arrangements.

The bank holds 40-byte records. Some unpacked KGB songs have eight
zero bytes after the last record. The loader accepts that padding.

## Decoding

Each event starts with a variable-length delay. The high nibble of the
status byte selects the command. The track number selects the channel.
A single `FF` ends the track. A delay of `8000` hex or more is valid only
at the end of a track, where the player treats it as zero. This avoids a
long silence at the end of Dune's `SEKENCE`.

Version 1 note-offs carry a key and a velocity. MegaRace's version 2
omits the velocity. The header gives no version number. The loader
selects version 2 for `.ha2` files and banks with keymaps. Otherwise it
tries version 1 first and retries with short note-offs if decoding fails.

A new note releases the previous key. A note-off for a different key
has no effect. Velocity and, in version 1, channel pressure can change
the output of either operator and the feedback. Pitch bends use one byte
with 64 at the centre. A patch can also transpose a note and slide it
once per tick. Control changes and polyphonic pressure appear in the
sequence view and have no effect on the sound.

A version 2 keymap assigns a separate instrument to each of 36 keys.
The player skips unmapped keys and references to other keymaps. The
instrument view lists the map and its patches separately. The voice
display shows the patch that actually sounded.

## Timing

The timer runs at 200.299 Hz. The player carries fractional timer
intervals and fractional sample frames into the next tick. For example,
a speed of `0180` hex alternates between one and two timer intervals.

Measures start at 1 and last 96 ticks. A repeat from measure 2 to
measure 3 plays measure 2 alone. A count of 3 plays that measure three
times in all, then continues to measure 3. A count of zero repeats
indefinitely. The reported duration includes all finite passes. For
an indefinite repeat it covers the introduction and one pass.

Version 2 repeats the whole song when the loop points are absent or
the pass count is positive. A section with a zero count lets the song
play its introduction just once.

## Playback

The sequence view shows the timed events, current program and sounding
key on each channel. At a section repeat the player resumes at the first
event of the requested measure and retains the active voices. At the end
of the song it releases the voices.

## Metadata

The decoder uses the filename as the title. The bank contains no patch
names.

## Errors

A missing FM bank or unrecognized first track offset declines the file.
A damaged HSQ or SQX stream gives `InvalidHeradCompression`. Overlapping
tracks, incomplete instruments or events, an invalid program number and a
song of zero duration give `InvalidHerad`.
A bank may contain up to 256 instruments. A tick may contain at most
4096 events.
