# AMUSIC / XMS-Tracker

**Extensions:** `.amd`, `.xms` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/amd.zig`

AMUSIC, the AdLib tracker by Elyssis, saves `.amd` modules: 26 instruments,
an order list of up to 128 entries, and up to 64 patterns of 64 rows for nine
channels. XMS-Tracker by MaDoKaN/E.S.G writes the same layout under its own
signature. Patterns are normally packed per track. Version `0x10` files store
them unpacked.

External reference:
[AdPlug AMD loader](https://github.com/adplug/adplug/blob/master/src/amd.cpp)
and the
[AdPlug Protracker replay](https://github.com/adplug/adplug/blob/master/src/protrack.cpp)
it feeds.

## Identification

A file of at least 1072 bytes is claimed when the nine bytes at offset 1062
are `3C 6F EF 51 55 EE 52 6F 52` (AMUSIC) or `MaDoKaN96` (XMS-Tracker). Other
files are declined. The extension only picks the label (`AMD` or `XMS`).

## File layout

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 24 | Title |
| 24 | 24 | Author |
| 48 | 26 × 34 | Instruments |
| 932 | 1 | Order length |
| 933 | 1 | Highest pattern number |
| 934 | 128 | Order list |
| 1062 | 9 | Signature |
| 1071 | 1 | Version. `0x10` means unpacked patterns |
| 1072 | rest | Pattern data |

The pattern count is the highest pattern number plus one.

An instrument takes 34 bytes. The register column is for channel 0.

| Offset | Size | Field | Register |
|-------:|-----:|-------|----------|
| 0 | 23 | Name | none |
| 23 | 1 | Modulator characteristics | `0x20` |
| 24 | 1 | Modulator KSL and level | `0x40` |
| 25 | 1 | Modulator attack and decay | `0x60` |
| 26 | 1 | Modulator sustain and release | `0x80` |
| 27 | 1 | Modulator waveform | `0xE0` |
| 28 | 5 | Carrier, same order | `0x23` to `0xE3` |
| 33 | 1 | Feedback and connection | `0xC0` |

An order entry below `0x80` names a pattern. An entry of `0x80 + n` jumps to
order position `n`.

### Unpacked patterns

Version `0x10` stores three-byte cells for every pattern, by pattern, then
row, then channel. Each pattern must contain all 64 rows.

### Packed patterns

Every other version stores tracks of 64 rows for one channel. The data
begins with nine 16-bit little-endian track numbers per pattern, one per
channel. A number of 576 or more assigns no track, so the channel reads no
cells in that pattern and keeps its running effect. A 16-bit track count
follows. Each stored track begins with a 16-bit number from 0 through 575
and contains 64 rows. A row byte with bit 7 set skips as many empty rows
as its low seven bits say. Any other byte starts a three-byte cell.

Two of Hydra's songs, `downtown.amd` and `nemesis intro.amd`, have high-bit
parameters in unused tracks. Reading one as a skip can hide the start of
the next track. If decoding fails and the file stores every assigned track
in numerical order, the loader tries both readings in the unused track.
It leaves that track blank only if it can account for exactly 64 rows
and find the next expected track number. Tracks used by the order list
always follow the usual decoding rules.

### Cells

```text
param      = byte0 & 0x7F
command    = byte1 & 0x0F
instrument = byte1 >> 4 | (byte2 & 1) << 4
semitone   = byte2 >> 4
octave     = (byte2 >> 1) & 7
note       = min(octave * 12 + semitone, 96)
```

Instrument 0 keeps the channel's instrument. Semitone 0 means no note, and 1
to 12 select C to B. The parameter is decimal: `tens = param / 10` and
`units = param % 10`.

## Decoding

### Effects

| Command | Effect |
|--------:|--------|
| 0 | Arpeggio over the note, note plus tens, and note plus units, one step per tick. Parameter 0 is no effect |
| 1 | Pitch slide up by the parameter every tick |
| 2 | Pitch slide down by the parameter every tick |
| 3 | Nonzero tens set the carrier volume to `tens × 7`, capped at 63. Otherwise the modulator volume becomes `units × 7` |
| 4 | Volume from the curve below. Sets the carrier, and the modulator too for additive instruments |
| 5 | Order jump to the parameter |
| 6 | Pattern break to row parameter in the next order position. Rows above 63 become 0 |
| 7 | 1 to 31 set the speed. Any other value sets the tick rate |
| 8 | Tone portamento toward the cell's note by the parameter per tick. 0 keeps the last speed |
| 9 | Extended command, selected by tens |

| Extended | Effect |
|---------:|--------|
| 0 | Tremolo depth (`0xBD` bit 7) on when units is nonzero, off otherwise |
| 1 | Vibrato depth (`0xBD` bit 6), the same way |
| 2 | Volume slide up by units on both operators |
| 3 | Volume slide down by units on both operators |
| 4 | Fine volume up by units on the carrier, and on the modulator for additive instruments |
| 5 | Fine volume down, likewise |
| 6 | Fine pitch up by units, once |
| 7 | Fine pitch down by units, once |
| 8 | Pattern delay of `units × speed` ticks |

Commands 10 to 15 and extended commands 9 to 12 do nothing. Volume slides
run on ticks where the row countdown is a multiple of 4. An order jump to
the current or an earlier position marks a song boundary. A pattern break
is ignored when an order jump or another break came earlier on the same row.

The volume curve maps parameters 0 to 63. Parameters of 64 and above give 63.

```text
00 00 00 01 01 02 02 03 03 04 04 05 05 06 06 07
07 08 09 09 0A 0A 0B 0C 0C 0D 0E 0E 0F 10 10 11
12 13 14 14 15 16 17 18 19 1A 1B 1C 1D 1E 1F 21
22 23 25 26 28 29 2B 2D 2E 30 32 35 37 3A 3C 3F
```

### Notes and volume

Volumes are amplitudes from 0 to 63. The level register receives
`63 - volume` plus the KSL bits of the instrument's level byte. A cell with an
instrument sets both volumes to `63 - (level & 63)` from that instrument and
writes them.

A note with any command but 8 strikes: `0xB0` is cleared, the instrument's
registers and `0xC0` are written, `0xBD` is set to 0, and the new frequency
goes out with key on, followed by the volumes. The `0xBD` write clears the
depth bits on the chip, as it does in AdPlug, and the next tremolo or
vibrato command writes the remembered value back.

The note is clamped to 1 to 96. Its octave is the block, and its semitone
picks an F-number:

```text
C    C#   D    D#   E    F    F#   G    G#   A    A#   B
340  363  385  408  432  458  485  514  544  577  611  647
```

A slide up that reaches 686 moves one octave up and halves the F-number. A
slide down that reaches 342 moves one octave down and doubles it. Octave 7
stops at 686 and octave 0 at 342. Tone portamento compares
`fnum + octave × 1024` and stops on the target.

The replay lives in `src/protrack.zig`, shared with
[Surprise! Adlib Tracker](sa2.md). The decoder turns each cell into one of
its effects on the fly, so the pattern view still shows the stored command.

## Timing

The tick rate starts at 50 Hz. Command 7 with a parameter of 0 selects
18.2 Hz, and 32 to 127 select that many Hz. The fractional frame is carried
between ticks and rescaled when the rate changes. The speed starts at 6.

Every tick first runs the arpeggios, slides, portamentos, and volume slides
of all channels. It then counts the row delay down, or plays the next row
when the delay is 0. A row resolves the order position, plays the nine cells
in channel order, sets the delay to `speed - 1` plus any pattern delay, and
advances. Row 64 moves to the next order position.

Reaching the end of the order list continues at position 0 and marks a song
boundary. Jump entries are followed until a pattern appears, and a jump to
the same or an earlier position marks a boundary. A chain of jumps that
never reaches a pattern also marks one and restarts at the first pattern
reachable from position 0. AdPlug stops on a jump to itself and hangs on a
longer cycle. The boundary is reported once the last row of the pass has
played all its ticks.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 64 rows. A cell shows its note, the instrument in decimal, and
the effect as the command digit with the tens and units of the parameter.
Commands 10 to 15 still display. Channel heads name the sounded pitch from
the AMD F-number table, where C is 340. The order view shows pattern
entries and jumps. The instrument bank lists instruments 1 to 26 and hides
those with no name and no register data. Live channel state shows the
instrument, last note, key on, and both operator levels. The playhead reports
order, row, pattern, speed, rate in Hz, and the last struck instrument.

The source loops, so single-file playback repeats.

## Metadata

The title and author are CP437, read up to the first NUL, with trailing
spaces removed. A byte `FF` reads as a space in every text field. The author
becomes the artist. An empty title leaves the file name.

## Errors

| Condition | Result |
|-----------|--------|
| Fewer than 1072 bytes or no signature | Decline (`null`) |
| Order length of 0 or above 128 | `InvalidAmd` |
| More than 64 patterns | `InvalidAmd` |
| An order entry whose low seven bits are 64 or more | `InvalidAmd` |
| Incomplete pattern data, track assignments or stored tracks | `InvalidAmd` |
| A stored track number above 575 | `InvalidAmd` |
| No pattern reachable from order position 0 | `InvalidAmd` |

An order entry may name a pattern beyond the stored set. The tracker shows
an empty pattern in that position. It also shows empty rows for a packed
track that the file never stores.

AdPlug's replay also differs in three effects. It turns commands 10 to 15
into arpeggios with the same parameter. Its conversion of extended command 2
also catches `E23` a second time, which leaves a volume slide down by 0,
where sehnsucht slides up by 3. It sets the carrier from command 3 without
the cap, so tens of 10 or more overflow the level register.
