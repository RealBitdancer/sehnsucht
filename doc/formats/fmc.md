# Faust Music Creator

**Extensions:** `.sng` (case-insensitive)
**Chip:** OPL2, up to nine melodic channels
**Module:** `src/formats/fmc.zig`

Faust Music Creator saves `.sng` modules: 32 instruments with their own
pitch shift, an order list of up to 256 entries, and patterns of 64 rows.
The channel count is stored and may be as high as 32. A song with more than
nine channels is rejected, because the replay plays one OPL2.

SNGPlay and Adlib Tracker 1.0 use the same extension. SNGPlay is tried
first and claims `ObsM`. This decoder then claims `FMC!`. Anything else is
left for [Adlib Tracker 1.0](adtrack.md).

External reference:
[AdPlug FMC loader](https://github.com/adplug/adplug/blob/master/src/fmc.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file is claimed when it starts with `FMC!`. Other files are declined.

## File layout

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 4 | `FMC!` |
| 4 | 21 | Title, of which 20 bytes are kept |
| 25 | 1 | Channel count |
| 26 | 256 | Order list |
| 282 | 2 | Unused |
| 284 | 32 × 48 | Instruments |
| 1820 | rest | Patterns |

The order list ends at the first entry of `0xFE` or `0xFF`. Earlier entries
must name a pattern the body actually holds.

An instrument is 48 bytes.

| Offset | Field |
|-------:|-------|
| 0 | Synthesis. Bit 0 clear means additive |
| 1 | Feedback, low three bits |
| 2 | Modulator, 12 bytes |
| 14 | Carrier, 12 bytes |
| 26 | Pitch shift, signed |
| 27 | Name, 21 bytes, of which 20 are kept |

An operator's 12 bytes are attack, decay, sustain, release, volume, KSL,
multiplier, waveform, sustain sound, KSR, vibrato, and tremolo. They are
packed into the usual five register bytes. The level register stores
`63 - volume`. The sustain nibble is stored inverted. The connection
register is the feedback in bits 1 to 3, and bit 0 is the opposite of the
synthesis bit.

### Patterns

The pattern count is however many whole or partial patterns fit in the body,
at most 64. Cells are three bytes, by pattern, then channel, then row. A
short body leaves the rest empty.

```text
note       = byte 0, low seven bits
instrument = bit 7 of byte 0, then the high nibble of byte 1, plus 1
command    = low nibble of byte 1
parameter  = byte 2
```

The instrument field is never zero. A cell with no instrument bits still
selects instrument 1.

## Decoding

| Command | Effect |
|--------:|--------|
| 0 | Arpeggio over the two nibbles. Parameter 0 is no effect |
| 1 | Pitch slide up by the parameter every tick |
| 2 | Pitch slide down by the parameter every tick |
| 3 | Tone portamento by the parameter per tick. 0 keeps the last speed |
| 4 | Vibrato with speed and depth in the two nibbles. Parameter 0 keeps the last values |
| 5 | Release |
| A | Volume slide every tick. The high nibble above the low one slides both volumes up by the difference, and the other way slides them down |
| B | Order jump |
| C | Both volumes set to the parameter, capped at 63 |
| D | Pattern break. Rows above 63 become 0 |
| E | Retrigger when the row countdown is a multiple of one plus the low nibble of the parameter |
| F | 0 stops the song. 1 to `0x1F` set the number of ticks per row |

Commands 6 to 9 and command F with a parameter of `0x20` or more have
no effect on playback.

Faust volumes are not the plain amplitudes used by the other trackers. A
struck note sets both volumes to 63, and each level register is then half of
`63 - volume + instrument level`, plus the KSL bits. An instrument change
does not itself rewrite the volumes. The instrument's pitch shift is added
to the F-number whenever the note is set. The F-number table puts C at 340.

## Timing

The timer runs at 50 Hz. A row starts out at six ticks, or 120 ms.
Command F can change the row length. The AdPlug FMC player keeps its
timer fixed even for commands that change the tempo in other trackers.
This matters in Yehar's `j0king al0ne.sng`, where treating `FFF` as a
tempo change would raise the rate to 102 Hz. After 64 rows the
player moves to the next order position.

Reaching the end of the order list continues at position 0 and marks a song
boundary. Command `F00` reports the boundary at once and the next tick
restarts the song.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows the stored
channel count and 64 rows. A cell shows its note, the instrument in decimal,
and the effect as a hex digit with the parameter in two hex digits. Channel
heads use the F-number table where C is 340. The order view shows the
pattern entries. The instrument bank lists instruments 1 to 32 and hides
those with no name and all-zero registers. The playhead reports order, row,
pattern, speed, the tick rate in Hz, and the last struck instrument.

The source loops, so single-file playback repeats.

## Metadata

The title and the instrument names are 20 CP437 bytes. Control bytes read
as spaces, and trailing spaces are removed. There is no author field. An
empty title leaves the file name.

## Errors

| Condition | Result |
|-----------|--------|
| No `FMC!` signature | Decline (`null`) |
| Fewer than 1820 bytes | `InvalidFmc` |
| A channel count of 0 or above 32 | `InvalidFmc` |
| More than nine channels | `TooManyChannels` |
| No pattern bytes | `InvalidFmc` |
| An order entry at or past the pattern count | `InvalidFmc` |
| No pattern reachable from order position 0 | `InvalidFmc` |

AdPlug plays a wider song across two OPL2 chips. sehnsucht rejects it.
Register writes match AdPlug's capture of `REVELAT.SNG` tick for tick.
