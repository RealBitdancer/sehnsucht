# Master Tracker

**Extensions:** `.mtr` (case-insensitive)
**Chip:** OPL2, up to nine melodic channels
**Module:** `src/formats/mtr.zig`

Master Tracker saves `.mtr` modules in two versions. Both carry named
instruments, an order list, a restart position, and patterns of 64 rows.
The channel count is stored in the file. A song with more than nine channels
is rejected, because the replay plays one OPL2.

External reference:
[AdPlug MTR loader](https://github.com/adplug/adplug/blob/master/src/mtr.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds. AdPlug's loader notes that the AKMTRK2 description is wrong in
several places, and the loader follows the files.

## Identification

A file is claimed when it starts with `MTRAC ` (version 1) or `MTRACK NC`
(version 2). Other files are declined.

## File layout

Version 1 packs its header into 50 bytes, then a timer and a device byte.

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 6 | `MTRAC ` |
| 6 | 20 | Title |
| 26 | rest of the 50 | Hex fields, separated by spaces |
| 50 | 2 | PIT timer, little-endian |
| 52 | 1 | Device byte, ignored |
| 53 | 256 | Order area |
| after | 64 × 64 | Instruments |
| after | rest | Patterns |

The hex fields are voices, patterns, order length, restart, and a file
length. Each count except the restart is stored as one less than its value.
Version 1 always has 64 instruments.

Version 2 stores the counts in the first 50 bytes and the title after them.

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 9 | `MTRACK NC` |
| 10 | rest of the 50 | Hex fields |
| 50 | 20 | Title |
| 70 | 256 | Order area |
| after | count × 64 | Instruments |
| after | rest | Patterns |

Its hex fields are voices, an unused voice count, patterns, order length,
instrument count, restart, a four-digit timer, and an eight-digit file
length. The same counts are stored as one less than their value. The
instrument count and the timer are stored as themselves.

The tick rate is `1193180 / timer` Hz, kept to 16 bits. A timer of 0 uses
`0x428F`, which is about 70 Hz.

Only the first order-length bytes of the order area are the order. The rest
is padding. The restart position must lie inside the order.

An instrument is 64 bytes. It is used when its marker byte is 2. An unused
instrument plays as silence.

| Offset | Size | Field | Register |
|-------:|-----:|-------|----------|
| 0 | 20 | Name | none |
| 20 | 1 | Marker. 2 means used | none |
| 21 | 1 | Modulator characteristics | `0x20` |
| 22 | 1 | Modulator KSL and level | `0x40` |
| 23 | 1 | Modulator attack and decay | `0x60` |
| 24 | 1 | Modulator sustain and release | `0x80` |
| 25 | 1 | Feedback and connection | `0xC0` |
| 26 | 1 | Modulator waveform | `0xE0` |
| 27 | 1 | Carrier characteristics | `0x23` |
| 28 | 1 | Carrier KSL and level | `0x43` |
| 29 | 1 | Carrier attack and decay | `0x63` |
| 30 | 1 | Carrier sustain and release | `0x83` |
| 31 | 1 | Unused | none |
| 32 | 1 | Carrier waveform | `0xE3` |
| 33 | 31 | Reserved | none |

### Patterns

Patterns follow the instruments, by pattern, then row, then channel. A cell
is four bytes. The file must contain every declared pattern. The player
keeps up to 128 patterns.

```text
octave     = signed high nibble of byte 0
semitone   = low nibble of byte 0
note       = 0 when byte 0 is 0, otherwise semitone + octave * 12
instrument = low six bits of byte 1
command    = low four bits of byte 2
parameter  = byte 3
```

The octave nibble is sign extended. The result of the note calculation is
stored in an unsigned byte. For example, `0x80` gives octave minus 8 and
note minus 96, stored as 160. Playback clamps sounding notes to 1 through 96.

## Decoding

| Command | Effect |
|--------:|--------|
| 0 | Arpeggio. The offsets are the sign-extended high nibble stored as an unsigned byte and the low nibble. Parameter 0 is no effect |
| 1 | Pitch slide up by the parameter every tick |
| 2 | Pitch slide down by the parameter every tick |
| 3 | Fine pitch up by the parameter, once |
| 4 | Fine pitch down by the parameter, once |
| 5 | Volume `63 - parameter` when the parameter is at most 63, and 63 otherwise |
| B | 0 stops the song. 1 to `0x1F` set the speed. `0x32` to `0xFF` are accepted and do not move the tick rate |
| F | 1 breaks to row 0 of the next order position. 2 is a key off. Other parameters do nothing |

For example, arpeggio parameter `0x90` gives offsets 249 and 0. The first
step reaches note 96 and the second returns to the original note.

Commands 6 to A and C to E do nothing. A key off clears the instrument
change on that cell. Notes, slides, and volumes otherwise behave as in
[Surprise! Adlib Tracker](sa2.md#notes-and-volume), with C at F-number 340.

## Timing

The rate comes from the PIT timer and does not change during the song. The
speed starts at 6. Command B changes it. A row lasts `speed` ticks, and row
64 moves to the next order position.

Reaching the end of the order list continues at the restart position and
marks a song boundary. Command `B00` reports the boundary at once and the
next tick restarts the song.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows the stored
channel count and 64 rows. A cell shows its note, the instrument in decimal,
and the effect as a hex digit with the parameter in two hex digits. Channel
heads name the sounded pitch from the F-number table where C is 340. The
order view shows the pattern entries and the restart position. The instrument
bank lists the stored instruments and hides those with no name and all-zero
registers. The playhead reports order, row, pattern, speed, the timer rate
in Hz, and the last struck instrument.

The source loops, so single-file playback repeats.

## Metadata

The title is 20 CP437 bytes. NUL and other control bytes read as spaces, and
trailing spaces are removed. Instrument names are 20 bytes the same way.
There is no author field. An empty title leaves the file name.

## Errors

| Condition | Result |
|-----------|--------|
| No `MTRAC ` or `MTRACK NC` signature | Decline (`null`) |
| A header shorter than 50 bytes, or hex fields that do not parse | `InvalidMtr` |
| Version 1 shorter than 53 bytes, or version 2 shorter than 70 | `InvalidMtr` |
| A restart position at or past the order length | `InvalidMtr` |
| More than 64 instruments | `InvalidMtr` |
| A timer rate that does not fit in 16 bits | `InvalidMtr` |
| More than nine channels | `TooManyChannels` |
| An incomplete instrument block or pattern | `InvalidMtr` |
| No pattern reachable from order position 0 | `InvalidMtr` |

AdPlug plays a wider song on a second OPL2. sehnsucht rejects it. With that
limit aside, register writes match AdPlug's captures of `CHIP.MTR` and
`AKMTEC.MTR` at each tick. sehnsucht plays the last row for its full
duration before reporting the boundary.
