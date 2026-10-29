# Surprise! Adlib Tracker

**Extensions:** `.sa2`, `.sat` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/sa2.zig`

Surprise! Adlib Tracker saves `.sat` modules, and its successor Surprise!
Adlib Tracker 2 saves `.sa2`. Both write one container under the `SAdT`
signature in nine versions: 31 instruments, an order list of up to 128
entries, and up to 64 patterns of 64 rows for nine channels. Versions 8 and 9 store tracks and assign them to patterns through
a track order. The format stores no title, so composers wrote one into the
instrument names.

External reference:
[AdPlug SA2 loader](https://github.com/adplug/adplug/blob/master/src/sa2.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file is claimed when it starts with `SAdT` followed by a version byte from
1 to 9. Other files, including later versions, are declined. The extension
only picks the label (`SA2` or `SAT`). The version byte alone decides the
layout, and `.sat` files of version 6 exist.

## File layout

The fields follow each other without gaps. Multi-byte values are
little-endian.

| Size | Field | Versions |
|-----:|-------|----------|
| 4 | `SAdT` | all |
| 1 | Version | all |
| 31 × 11 | Instruments | 1 to 3 |
| 31 × 15 | Instruments with arpeggio bytes | 4 to 9 |
| 29 × 17 | Instrument names | all |
| 3 | Unused | all |
| 128 | Order list | all |
| 127 | Unused | 1 |
| 2 | Pattern count | all |
| 1 | Order length | all |
| 1 | Restart position | all |
| 2 | Tempo | all |
| 256 | Arpeggio table values | 5 to 9 |
| 256 | Arpeggio table commands | 5 to 9 |
| 576 | Track order, 64 patterns of nine bytes | 8, 9 |
| 2 | Channel mask | 9 |
| rest | Pattern or track data | all |

The versions differ in more than the header:

| Version | Note offset | Cells | Tempo unit |
|--------:|------------:|-------|------------|
| 1, 2 | 24 | 5 bytes, by pattern | Hz |
| 3 to 5 | 12 | 5 bytes, by pattern | Hz |
| 6 | 0 | 5 bytes, by pattern | Hz |
| 7 | 0 | 3 bytes, by pattern | bpm |
| 8, 9 | 0 | 3 bytes, by track | bpm |

An instrument holds eleven register bytes. The 15-byte form adds the
arpeggio start and speed, then two bytes of editor state that are ignored.

| Offset | Field | Register |
|-------:|-------|----------|
| 0 | Feedback and connection | `0xC0` |
| 1 | Modulator characteristics | `0x20` |
| 2 | Carrier characteristics | `0x23` |
| 3 | Modulator attack and decay | `0x60` |
| 4 | Carrier attack and decay | `0x63` |
| 5 | Modulator sustain and release | `0x80` |
| 6 | Carrier sustain and release | `0x83` |
| 7 | Modulator waveform | `0xE0` |
| 8 | Carrier waveform | `0xE3` |
| 9 | Modulator KSL and level | `0x40` |
| 10 | Carrier KSL and level | `0x43` |
| 11 | Arpeggio start | none |
| 12 | Arpeggio speed | none |

The register column is for channel 0. A name is a Pascal string: a length
byte and 16 characters. Only instruments 1 to 29 have one.

Order entries are pattern numbers. The format has no jump entries.

### Pattern data

Versions 1 to 7 store whole patterns, one after another, by row, then
channel. Pattern `p` on channel `c` plays its own column of cells. A body
shorter than the patterns need leaves the missing cells empty. At most 64
patterns are read.

Versions 8 and 9 store tracks of 64 three-byte rows, one after another. The
track order gives each pattern nine bytes, one per channel. A byte of 0
assigns no track, so the channel reads no cells in that pattern and keeps
its running effect. A byte of `n` assigns track `n - 1`. At most 576 tracks
are read, and a track the file never stores plays empty rows.

Version 9 adds a channel mask. Channel `c` plays when bit `15 - c` is set,
so a mask of `FF80` enables all nine. A masked channel never reads a cell.

### Cells

A five-byte cell is note, instrument, command, and two parameters. The low
four bits of the command byte select the command. A nonzero note gains the
version's note offset, modulo 256.

A three-byte cell packs the same fields:

```text
note       = byte0 >> 1
instrument = (byte0 & 1) << 4 | byte1 >> 4
command    = byte1 & 0x0F
param1     = byte2 >> 4
param2     = byte2 & 0x0F
```

The parameter is `(param1 << 4) + param2`, modulo 256. Note 0 means no
note, 1 to 96 run from C in octave 0 to B in octave 7, and 127 is key off.
Other notes play as 96. Instrument 0 keeps the channel's instrument.

## Decoding

### Effects

| Command | Effect |
|--------:|--------|
| 0 | Arpeggio over the note, note plus param1, and note plus param2, one step per tick. Parameter 0 is no effect |
| 1 | Pitch slide up by the parameter every tick |
| 2 | Pitch slide down by the parameter every tick |
| 3 | Tone portamento toward the cell's note by the parameter per tick. 0 keeps the last speed |
| 4 | Vibrato with speed param1 and depth param2. Parameter 0 keeps the last values |
| 5 | Tone portamento with the last speed, plus a volume slide |
| 6 | Vibrato with the last values, plus a volume slide |
| 8 | Release. The key goes off and the note fades by its release rate |
| A | Volume slide. A nonzero param1 slides both volumes up by param1, otherwise down by param2 |
| B | Order jump to the parameter |
| C | Both volumes set to the parameter, capped at 63 |
| D | Pattern break to row parameter in the next order position. Rows above 63 become 0 |
| F | 0 stops the song. 1 to `0x1F` set the speed, and `0x32` to `0xFF` set the tempo |

Commands 5 and 6 slide the volume the way command A does. Commands 7, 9, and
E do nothing, and neither do command F values from `0x20` to `0x31`. Volume
slides run on ticks where the row countdown is a multiple of 4. Vibrato
advances a 64-step phase `speed` times per tick. Each step moves the
F-number by a triangle table value from 1 to 16 divided by
`16 - min(depth, 14)`, up in the first and last quarter of the cycle and
down in between.

An order jump to the current or an earlier position marks a song boundary.
A pattern break is ignored when an order jump or another break came earlier
on the same row.

### Arpeggio table

Versions 5 to 9 carry a shared table of 256 steps. Each step is a value and
a command. A channel whose instrument has a nonzero arpeggio start runs the
table on every tick, before the effects. A struck note moves the channel to
the instrument's start position. After each step the channel waits
`speed - 1` ticks, modulo 256.

| Command | Step |
|--------:|------|
| 0 | Nothing beyond the note |
| 1 to 251 | Waveforms. Nonzero tens set the carrier waveform to `tens - 1`, and nonzero units set the modulator waveform to `units - 1` |
| 252 | Both volumes set to the value, capped at 63. The channel's own note plays |
| 253 | Key off |
| 254 | Jump to the step the value names, which then supplies the note |
| 255 | Hold. The table stops here until the next note |

After the command, the step's value picks the pitch unless the command is
252. Values up to 96 transpose the channel's note by that many semitones,
and values of 100 or more play note `value - 100`. Values from 97 to 99 keep
the current pitch. The frequency is written and the position advances,
except on a hold. Version 4 stores arpeggio starts but no table, so they do
nothing.

### Notes and volume

Volumes are amplitudes from 0 to 63. The level register receives
`63 - volume` plus the KSL bits of the instrument's level byte. A cell with an
instrument sets both volumes to `63 - (level & 63)` from that instrument and
writes them.

A note with any command but 3 strikes, unless it is a key off: `0xB0` is
cleared, the instrument's registers and `0xC0` are written, `0xBD` is set to
0, and the new frequency goes out with key on, followed by the volumes. A
key off clears the key bit and writes the frequency.

The note's octave is the block, and its semitone picks an F-number:

```text
C    C#   D    D#   E    F    F#   G    G#   A    A#   B
340  363  385  408  432  458  485  514  544  577  611  647
```

A slide up that reaches 686 moves one octave up and halves the F-number. A
slide down that reaches 342 moves one octave down and doubles it. Octave 7
stops at 686 and octave 0 at 342. Tone portamento compares
`fnum + octave × 1024` and stops on the target.

The replay lives in `src/protrack.zig`, shared with
[AMUSIC](amd.md). The two formats differ only in their cells, effects, and
timing.

## Timing

A tick lasts `5 / (2 × tempo)` seconds, so a tempo of 125 is 50 Hz.
Versions 1 to 6 store the rate in Hz, and the loader converts it with
integer division, `hz × 125 / 50`. The result must fit in 16 bits, so the
highest accepted rate is 26,214 Hz. Command F sets the tempo directly in
every version. The player carries the fractional frame between ticks and
rescales it when the tempo changes. The speed starts at 6.

Every tick first runs the arpeggio table, slides, portamentos, vibratos, and
volume slides of all channels. It then counts the row delay down, or plays
the next row when the delay is 0. A row plays the nine cells in channel
order, sets the delay to `speed - 1`, and advances. Row 64 moves to the next
order position.

Reaching the end of the order list continues at the restart position and
marks a song boundary. The boundary is reported once the last row of the
pass has played all its ticks. Command `F00` reports the boundary at once.
The next tick keys off all nine channels, clears `0xBD`, resets every
channel, and starts again at order position 0 with speed 6 and the initial
tempo.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 64 rows. A cell shows its note, the instrument in hex, and the
effect as the command digit with the parameter in two hex digits. Commands
without an effect still display. Channel heads name the sounded pitch from
the F-number table above, where C is 340. The order view shows the pattern
entries and the restart position. The instrument bank lists instruments 1 to
31 and hides those with no name and all-zero registers. Live channel state
shows the instrument, last note, key on, and both operator levels. The
playhead reports order, row, pattern, speed, tempo in bpm, and the last
struck instrument.

The source loops, so single-file playback repeats.

## Metadata

The format has no title field. By custom the song title sits in the
instrument names between double quotes. sehnsucht joins the 29 names with
single spaces, skipping empty ones and trimming trailing spaces and NULs
from each, then takes the text between the first and the last double quote,
trimmed of spaces. With fewer than two quotes the file name stays. Names are
CP437 and read up to their length byte. There is no author field.

## Errors

| Condition | Result |
|-----------|--------|
| Four bytes or fewer, no `SAdT` signature, or a version outside 1 to 9 | Decline (`null`) |
| A header cut short | `InvalidSa2` |
| A pattern count of 0 or above 64 | `InvalidSa2` |
| An order length of 0 or above 128, or a restart position at or past it | `InvalidSa2` |
| An order entry at or past the pattern count | `InvalidSa2` |
| A tempo outside 1 to 65,535 after conversion | `InvalidSa2` |

A partial last cell reads its missing bytes as 0. In versions 1 to 6 the
instrument byte can exceed 31. Such instruments play with all-zero registers,
where AdPlug reads past its instrument table.

AdPlug plays versions 1 to 7 one channel off. Its default track order uses
the track index where the format expects the index plus one, so channel 0
of the first pattern stays silent, every other channel plays the column to
its left, and channel 0 plays channel 8 of the previous pattern. AdPlug's
source marks the line with `+ 1 ???`. Thirteen songs in the Modland
collection exist both as version 1 files and as version 8 or 9 files with an
explicit track order, and the track order puts every column on its own
channel. sehnsucht does the same. With the shift put back, its register
writes match AdPlug's reference capture of `TUBES.SAT` tick for tick.

AdPlug halts for good after `F00`, and sehnsucht restarts the song. AdPlug
also reports a song boundary as soon as the row that causes it is played.
