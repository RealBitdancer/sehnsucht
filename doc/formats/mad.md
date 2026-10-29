# Mlat Adlib Tracker

**Extensions:** `.mad` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/mad.zig`

Mlat Adlib Tracker saves `.mad` modules with nine instruments, one for each
channel, patterns of 32 rows, and an order list. A cell is a single byte that
holds a note, a release, or a pattern break. There are no effect parameters,
no instrument changes, and no speed, so every row lasts exactly one tick of
the file's timer.

External reference:
[AdPlug MAD loader](https://github.com/adplug/adplug/blob/master/src/mad.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file is claimed when it starts with `MAD+`. Other files are declined.

## File layout

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 4 | `MAD+` |
| 4 | 9 × 20 | Instruments |
| 184 | 1 | Unused |
| 185 | 1 | Order length |
| 186 | 1 | Pattern count |
| 187 | 1 | Timer in Hz |
| 188 | patterns × 288 | Pattern data |
| after | order length | Order list |

An instrument takes 20 bytes. The register column is for channel 0.

| Offset | Size | Field | Register |
|-------:|-----:|-------|----------|
| 0 | 8 | Name | none |
| 8 | 1 | Carrier characteristics | `0x23` |
| 9 | 1 | Modulator characteristics | `0x20` |
| 10 | 1 | Carrier KSL and level | `0x43` |
| 11 | 1 | Modulator KSL and level | `0x40` |
| 12 | 1 | Carrier attack and decay | `0x63` |
| 13 | 1 | Modulator attack and decay | `0x60` |
| 14 | 1 | Carrier sustain and release | `0x83` |
| 15 | 1 | Modulator sustain and release | `0x80` |
| 16 | 1 | Carrier waveform | `0xE3` |
| 17 | 1 | Modulator waveform | `0xE0` |
| 18 | 2 | Unused | none |

There is no feedback and connection byte, so `0xC0` is always written as 0
and every instrument is a plain FM pair.

Patterns follow one another. Each holds 32 rows of nine cells, by row and
then channel, one byte per cell. The order list comes after the last
pattern. Each order byte is a pattern number plus one.

## Decoding

| Cell byte | Meaning |
|----------:|---------|
| 0 | Nothing |
| 1 to 96 | Note, from C in octave 0 to B in octave 7 |
| `FE` | Pattern break to row 0 of the next order position |
| `FF` | Release. The key goes off and the note fades by its release rate |
| other | Nothing |

The loader subtracts one from every order byte, modulo 256. A result of
`0x80` or more is an order jump to position `result - 0x80`, as in
[AMUSIC](amd.md), so a stored 0 becomes a jump to position 127.

Channel `n` plays instrument `n` for the whole song, and both of its volumes
start at `63 - (level & 63)` from that instrument. A note strikes the way it
does in [Surprise! Adlib Tracker](sa2.md#notes-and-volume): `0xB0` is
cleared, the instrument's registers and `0xC0` are written, `0xBD` is set to
0, and the frequency goes out with key on, followed by the volumes. The
F-number table is the SA2 table, with C at 340.

## Timing

The timer byte is the tick rate in Hz. A timer of 0 plays at 18.2 Hz. The
speed is fixed at 1, so each row plays on its own tick and a pattern lasts
32 ticks. Row 32 moves to the next order position.

Reaching the end of the order list continues at position 0 and marks a song
boundary, as does an order jump to the current or an earlier position.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 32 rows. A cell shows its note or `===` for a release, and a
pattern break shows as effect `D00`. Channel heads name the sounded pitch
from the SA2 F-number table. The order view shows the pattern entries. The
instrument bank lists the nine instruments and hides those with no name and
all-zero registers. Live channel state shows the instrument, last note, key
on, and both operator levels. The playhead reports order, row, pattern,
speed, rate in Hz, and the last struck instrument. If the timer byte is zero,
the tracker shows the fallback rate of 18.2 Hz in place of a zero tempo.

The source loops, so single-file playback repeats.

## Metadata

The format has no title or author. Instrument names are eight CP437 bytes.
NUL and other control bytes read as spaces, and trailing spaces are removed.

## Errors

| Condition | Result |
|-----------|--------|
| No `MAD+` signature | Decline (`null`) |
| Fewer than 188 bytes | `InvalidMad` |
| An order length or pattern count of 0 | `InvalidMad` |
| Pattern data or order list cut short | `InvalidMad` |
| No pattern reachable from order position 0 | `InvalidMad` |

AdPlug reads past the end of a short file and takes its refresh rate
straight from the timer byte, so a timer of 0 asks it for a rate of 0 Hz.
sehnsucht rejects the short file and plays the zero timer at the PC's
default 18.2 Hz. With those two cases aside, its register writes match
AdPlug's reference capture of `TOCCATA.MAD` tick for tick.
