# DeFy Adlib Tracker

**Extensions:** `.dtm` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/dtm.zig`

DeFy Adlib Tracker saves `.dtm` modules: a title and author, a 16 line
description, named instruments, an order list of up to 100 entries, and
packed patterns of 64 rows. The same extension is used by several unrelated
trackers. Only the `DeFy DTM ` signature is claimed.

External reference:
[AdPlug DTM loader](https://github.com/adplug/adplug/blob/master/src/dtm.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file is claimed when it starts with `DeFy DTM `. Other files are declined.

## File layout

| Size | Field |
|-----:|-------|
| 12 | Id, starting `DeFy DTM ` |
| 1 | Version. Only `0x10` is played |
| 20 | Title. The last byte is unused |
| 20 | Author. The last byte is unused |
| 1 | Pattern count |
| 1 | Index of the last instrument |
| 16 lines | Description. Each line is a length byte, at most 80, and that many bytes |
| per instrument | A length byte up to 12, the name, and 12 register bytes |
| 100 | Order list |
| rest | Packed patterns |

The instrument count is the last index plus one, and it must be from 9 to
128. Each pair of register bytes starts with the carrier. The pairs give
characteristics, level, attack and decay, and sustain and release. The
feedback and connection byte comes next, then the two waveforms and one
unused byte.

The order list ends at the first entry with bit 7 set. `0xFF` restarts at
position 0. Any other such entry restarts at `entry - 0x80`, which must be
an earlier position. Entries before the marker are pattern numbers.

### Patterns

Each pattern is a 16 bit length and that many packed bytes. A byte whose
high nibble is `0xD` repeats the next byte as many times as its low nibble.
Any other byte is stored once. The result must be exactly 1152 bytes, which
is 64 rows of nine two byte events. A run that would pass that size is cut,
and a short result is rejected.

An event whose first byte is `0x80` sets the instrument to the second byte
plus one, when that byte is inside the instrument count. Any other event is
a note and an effect:

```text
note      = 0 or 127 unchanged, otherwise byte 0 plus 1
command   = high nibble of byte 1
parameter = low nibble of byte 1
```

Note 127 is a key off. A stored 1 becomes note 2, which plays C sharp in
octave 0.

## Decoding

| Command | Effect |
|--------:|--------|
| 0 | Pattern break to row 0 when the parameter is 1. Other parameters do nothing |
| 1 | Pitch slide up, one step per tick, for as many ticks as the parameter |
| 2 | Pitch slide down, the same way |
| A | Carrier volume `63 - parameter` |
| B | Modulator volume `63 - parameter` |
| C | Carrier volume, the same as A |
| E | Panning. OPL2 has no panning here, so it does nothing |
| F | Speed, when the parameter is not 0 |

The slides keep writing the current frequency on the ticks after the count
runs out. Channels start on instruments 1 to 9, and both volumes start from
those instruments' levels. The F-number table puts C at 363:

```text
C    C#   D    D#   E    F    F#   G    G#   A    A#   B
363  385  408  432  458  485  514  544  577  611  647  686
```

## Timing

The tick rate is fixed at 18.2 Hz. The speed starts at 2 and command F
changes it. A row lasts `speed` ticks. Row 64 moves to the next order
position.

Reaching the end of the order list continues at the restart position and
marks a song boundary.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 64 rows. A cell shows its note, the instrument in decimal, and
the effect as a hex digit with its parameter. Channel heads use the table
above. The order view shows the pattern entries and the restart position.
The instrument bank lists every stored instrument and hides those with no
name and all-zero registers. The description is not shown. The playhead
reports order, row, pattern, speed, and the last struck instrument. Its rate
field stays 0, which is this fixed 18.2 Hz clock.

The source loops, so single-file playback repeats.

## Metadata

The title and author are 19 CP437 bytes. Instrument names are their length
byte and up to 12 characters. Control bytes read as spaces, and trailing
spaces are removed. An empty title leaves the file name. The author becomes
the artist.

## Errors

| Condition | Result |
|-----------|--------|
| No `DeFy DTM ` signature | Decline (`null`) |
| A header, description, name, or register block cut short | `InvalidDtm` |
| A version other than `0x10`, or a pattern count of 0 | `InvalidDtm` |
| Fewer than 9 instruments, or more than 128 | `InvalidDtm` |
| A description line or a name longer than its limit | `InvalidDtm` |
| An order marker whose restart is not an earlier position | `InvalidDtm` |
| An order entry at or past the pattern count | `InvalidDtm` |
| A packed pattern that does not expand to 1152 bytes | `InvalidDtm` |
| No pattern reachable from order position 0 | `InvalidDtm` |

Register writes match AdPlug's capture of `DTM-TRK1.DTM` through its last
tick. The player then finishes the delayed effects on the final row.
