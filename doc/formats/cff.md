# BoomTracker

**Extensions:** `.cff` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/cff.zig`

BoomTracker, the CUD-FM tracker, saves `.cff` modules: 47 named instruments,
an order list of up to 64 entries, and up to 36 patterns of 64 rows. The
module may be stored packed. A fixed postcard string separates the
instruments from the title, which is how a damaged file is told from a short
one.

External reference:
[AdPlug CFF loader](https://github.com/adplug/adplug/blob/master/src/cff.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file is claimed when it starts with `<CUD-FM-File>` followed by `1A DE E0`.
Other files are declined.

## File layout

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 16 | `<CUD-FM-File>` and `1A DE E0` |
| 16 | 1 | Version byte, ignored |
| 17 | 2 | Size of the following module, little-endian |
| 19 | 1 | Nonzero when the module is packed |
| 20 | 12 | Unused |
| 32 | size | Packed or plain module |

A packed module starts with `YsComp`, byte `07`, `CUD1997`, byte `1A`, and
byte `04`. The rest is a bitstream, least significant bit first. Codes start
at 9 bits and grow up to 16.

| Code | Meaning |
|-----:|---------|
| 0 | End |
| 1 | Start a new block and reset to 9 bit codes |
| 2 | Read the following codes one bit wider |
| 3 | Repeat. Two bits give a length minus one, then a count whose width is `4 <<` the next two bits. The last `length` output bytes are copied `count` times |
| other | A value below 260 is the literal `value - 4`. A larger value is a stored string. The string just written grows by the first byte of this one and is saved |

A plain module, or the unpacked bytes, is the following record and then the
patterns.

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 47 × 32 | Instruments |
| 1504 | 1 | Pattern count, 1 to 36 |
| 1505 | 31 | `CUD-FM-File - SEND A POSTCARD -` |
| 1536 | 20 | Author |
| 1556 | 20 | Title |
| 1576 | 64 | Order list |
| 1640 | 1 | Unused |
| 1641 | rest | Patterns, 1728 bytes each |

An instrument is 12 register bytes and a 20 byte name. The registers are
characteristics, level, attack and decay, and sustain and release, carrier
then modulator, followed by feedback and connection, the two waveforms, and
one unused byte.

The order list ends at the first entry after position 0 whose high bit is
set. Earlier entries must be below 36. An entry beyond the stored patterns
plays and displays an empty pattern.

A pattern is 64 rows of nine three byte events, by row and then channel.
Byte 0 is the note, and `0x6D` is a key off. Byte 1 is an effect letter.
Byte 2 is the parameter. A parameter of 0 keeps the last nonzero parameter
on that channel in the pattern, which is what effects D, E, F, and J read.

## Decoding

| Letter | Effect |
|-------:|--------|
| A | Speed. 0 becomes 1 |
| B | Carrier waveform, unless the parameter is `0x0F` |
| C | Modulator volume `63 - parameter`, capped at 63 |
| D | Fine volume slide. A nonzero low nibble of the remembered parameter slides the carrier down, otherwise the high nibble slides it up. Additive instruments slide the modulator too |
| E | Fine pitch down by the remembered parameter, once |
| F | Fine pitch up by the remembered parameter, once |
| G | Carrier volume `63 - parameter`, capped at 63 |
| H | Tempo back to 125 when the parameter is below 16. Larger parameters do nothing |
| I | Instrument, when the parameter is below 47. The cell then has no effect |
| J | Arpeggio by the two nibbles of the remembered parameter. A remembered 0 is no effect |
| K | Order jump |
| L | Pattern break to the parameter, and rows above 63 become 0 |
| M | Tremolo depth from the high nibble and vibrato depth from the low nibble, on `0xBD` |

Other letters do nothing. Channels start on instruments 1 to 9. The note
table is the DeFy table, with C at 363, given in
[DeFy Adlib Tracker](dtm.md#decoding).

## Timing

The tempo stays at 125, which is 50 Hz. Command A changes the number of
ticks in a row. The initial speed is six ticks per row.
Row 64 moves to the next order position.

Reaching the end of the order list continues at position 0 and marks a song
boundary. An order jump to the current or an earlier position does the same.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 64 rows. A cell shows its note, the instrument in decimal, and
an effect letter with its parameter in two hex digits. An instrument letter
shows the instrument instead of the letter. Channel heads use the DeFy
F-number table. The order view shows the pattern entries. The instrument
bank lists instruments 1 to 47 and hides those with no name and all-zero
registers. The playhead reports order, row, pattern, speed, tempo in bpm,
and the last struck instrument.

The source loops, so single-file playback repeats.

## Metadata

The title and author are 20 CP437 bytes. Instrument names are 20 bytes the
same way. Control bytes read as spaces, and trailing spaces are removed. An
empty title leaves the file name. The author becomes the artist. The postcard
is a check, not a credit.

## Errors

| Condition | Result |
|-----------|--------|
| No CUD-FM signature | Decline (`null`) |
| A header cut short, or a size below the packer signature | `InvalidCff` |
| Packed data that is not YsComp, or a bitstream that runs past its limits | `InvalidCff` |
| A module shorter than one pattern, or a postcard that does not match | `InvalidCff` |
| A pattern count of 0 or above 36, or pattern bytes cut short | `InvalidCff` |
| An order entry of 36 or more before the end marker | `InvalidCff` |
| No pattern reachable from order position 0 | `InvalidCff` |

AdPlug turns effect H with a parameter of 16 or more into a tempo of 0,
which stops the clock. sehnsucht ignores that parameter. Register writes
match AdPlug's capture of `SAILOR.CFF` through its last tick. The player
then finishes the delayed effects on the final row.
