# Digital-FM

**Extensions:** `.dfm` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/dfm.zig`

Digital-FM saves `.dfm` modules with 32 named instruments, an order list of up to
128 entries, and up to 64 patterns of 64 rows for nine channels. Patterns are
stored sparsely, with an effect byte only where a cell needs one. Many files
in circulation were converted from HSC, RAD, or S3M modules and say so in
their song info.

External reference:
[AdPlug DFM loader](https://github.com/adplug/adplug/blob/master/src/dfm.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file is claimed when it starts with `DFM` followed by `1A`. Other files are
declined.

## File layout

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 4 | `DFM` and `1A` |
| 4 | 1 | Major version, 0 or 1 |
| 5 | 1 | Minor version |
| 6 | 33 | Song info, a Pascal string of up to 32 characters |
| 39 | 1 | Initial speed |
| 40 | 32 × 12 | Instrument names, Pascal strings of up to 11 characters |
| 424 | 32 × 11 | Instruments |
| 776 | 128 | Order list |
| 904 | 1 | Pattern count, at most 64 |
| 905 | rest | Patterns |

A Pascal string is a length byte followed by the characters, padded to the
field size. An instrument holds eleven register bytes. The register column
is for channel 0.

| Offset | Field | Register |
|-------:|-------|----------|
| 0 | Modulator characteristics | `0x20` |
| 1 | Carrier characteristics | `0x23` |
| 2 | Modulator KSL and level | `0x40` |
| 3 | Carrier KSL and level | `0x43` |
| 4 | Modulator attack and decay | `0x60` |
| 5 | Carrier attack and decay | `0x63` |
| 6 | Modulator sustain and release | `0x80` |
| 7 | Carrier sustain and release | `0x83` |
| 8 | Modulator waveform | `0xE0` |
| 9 | Carrier waveform | `0xE3` |
| 10 | Feedback and connection | `0xC0` |

The order list ends at the first entry of `0x80`, or after 128 entries.
Entries above `0x80` are jumps to order position `entry - 0x80`, as in
[AMUSIC](amd.md).

### Patterns

Each stored pattern starts with its pattern number, then 64 rows of nine
cells, by row and then channel. A cell is one note byte, followed by an
effect byte when bit 7 of the note byte is set. Patterns may appear in any
order, and a pattern stored twice keeps its last copy. Patterns that are
never stored play empty rows. The pattern view includes these empty patterns
when the order list refers to them. For example, `whale's voyage - painful
emptyness.dfm` stores patterns 0 through 14 and ends on pattern 15.

## Decoding

### Notes

The low four bits of the note byte are the semitone and bits 4 to 6 the
octave. A semitone of 15 is a key off. Otherwise the note is
`octave × 12 + semitone`, so semitones 1 to 12 run from C to B and a note
byte of 0 is no note. The F-number table is the SA2 table, with C at 340.

### Effects

The top three bits of the effect byte select the command and the low five
bits are the parameter `p`.

| Command | Effect |
|--------:|--------|
| 0 | Nothing |
| 1 | Instrument `p + 1`. The cell has no other effect |
| 2 | Volume `63 - 2p` on the carrier, and on the modulator for additive instruments |
| 3 | Speed `p`. A speed of 0 becomes 1 |
| 4 | Fine pitch up by `p`, once |
| 5 | Fine pitch down by `p`, once |
| 6 | Nothing |
| 7 | Pattern break to row `p` in the next order position |

A cell with an instrument sets both volumes from that instrument's levels.
A note strikes and fades the way it does in
[Surprise! Adlib Tracker](sa2.md#notes-and-volume). An order jump to the
current or an earlier position marks a song boundary, and a pattern break is
ignored when an order jump or another break came earlier on the same row.

## Timing

Digital-FM ticks at a fixed 125 Hz. The speed starts at the header value
and command 3 changes it. Every tick runs the running effects, then counts
the row delay down or plays the next row. Row 64 moves to the next order
position.

Reaching the end of the order list continues at position 0 and marks a song
boundary.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 64 rows. A cell shows its note, the instrument in decimal, and
the effect as the command digit with its parameter in two hex digits. Channel
heads name the sounded pitch from the SA2 F-number table. The order view
shows pattern entries and jumps. The instrument bank lists instruments 1 to
32 and hides those with no name and all-zero registers. Live channel state
shows the instrument, last note, key on, and both operator levels. The
playhead reports order, row, pattern, speed, rate in Hz, and the last struck
instrument.

The source loops, so single-file playback repeats.

## Metadata

The song info becomes the title. Instrument names come from their Pascal
strings. Both are CP437, with control bytes read as spaces and trailing
spaces removed. There is no author field. An empty song info leaves the file
name.

## Errors

| Condition | Result |
|-----------|--------|
| No `DFM` and `1A` signature | Decline (`null`) |
| Fewer than 905 bytes | `InvalidDfm` |
| A major version above 1 | `InvalidDfm` |
| A song info longer than 32 or a name longer than 11 characters | `InvalidDfm` |
| An initial speed of 0 | `InvalidDfm` |
| More than 64 patterns | `InvalidDfm` |
| A stored pattern number at or past the pattern count | `InvalidDfm` |
| A missing pattern number, note or effect byte | `InvalidDfm` |
| No pattern reachable from order position 0 | `InvalidDfm` |

AdPlug accepts a speed of 0, which makes every row last 256 ticks. Every
file in the Modland collection is complete and has a nonzero speed.
The register writes in `ADAGIO.DFM` match AdPlug's
reference at each tick. sehnsucht plays the last row for its full duration
before reporting the boundary.
