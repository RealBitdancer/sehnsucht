# Scream Tracker 3

**Extensions** `.s3m`, `.as3m` (case-insensitive)
**Chip** OPL2 with optional PCM
**Module** `src/formats/s3m.zig`

Scream Tracker 3 stores a song as an order list, packed patterns and a bank of
instruments. A song can use AdLib voices and sampled instruments in the same
pattern. Both extensions use the same decoder and report `S3M`.

[ModdingWiki](https://moddingwiki.shikadi.net/wiki/S3M_Format) describes the
file layout. [The S3M Format](https://pollak.thebe.de/b/the-s3m-format/)
covers Scream Tracker playback and the differences between sound cards.
The [OpenMPT effect reference](https://wiki.openmpt.org/Manual:_Effect_Reference)
also covers later additions such as PCM pan slides.

## Identification

sehnsucht looks for `SCRM` at byte 44. Without it the decoder declines the
file. A recognized module needs a 96-byte header, at least one active melodic
AdLib channel and at least one melodic AdLib instrument. PCM-only modules
fall outside the scope of this player.

## File layout

Integers are little-endian. Offsets in the tables below are decimal.
The file and the sum of the stored sample sizes each have a 16 MiB limit.
The second check bounds memory use when instruments share sample data.

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 28 | Song title |
| 28 | 2 | Marker `1A` or `0A`, then module type `10` (hex) |
| 32 | 6 | Counts of orders, instruments and patterns, one word each |
| 38 | 2 | Flags, including fast volume slides in bit 6 |
| 40 | 2 | Creator and version |
| 42 | 2 | Sample format, 1 for signed PCM, otherwise unsigned |
| 44 | 4 | `SCRM` |
| 48 | 3 | Global volume, speed and tempo |
| 51 | 1 | PCM master volume in bits 0 through 6, stereo in bit 7 |
| 53 | 1 | Value 252 announces a panning table |
| 64 | 32 | Channel assignments |
| 96 | variable | Orders, instrument pointers, pattern pointers and optional panning table |

There are 1 to 256 orders, up to 255 instruments and 1 to 254 patterns.
Each order is one byte. Pattern numbers start at zero. Order 254 skips a
position and 255 ends the list. Other out-of-range pattern numbers also skip
a position. There must be a playable pattern before the end.

Each pointer is a word giving the file offset in 16-byte paragraphs. Zero
denotes an empty instrument or pattern. The optional panning table contains
one byte per channel. Bit 5 enables the low four bits as a position from
0 (left) to 15 (right).

## Decoding

### Instruments

Instrument numbers start at 1. Each header occupies 80 bytes. It gives the
type at 0, a 12-byte filename at 1, default volume at 28, a 32-bit C4 rate at
32 and a 28-byte display name at 48. Volumes stop at 64. A zero C4 rate
selects 8363 Hz. Type 0 is empty.

Type 2 holds a two-operator patch. Bytes 16 through 25 give five pairs of
modulator and carrier values for OPL registers `20`, `40`, `60`, `80` and
`E0` (hex). Byte 26 supplies feedback and connection for register `C0`.
The signature at 76 is `SCRI`. Some modules use `SCRS` here too.
The reserved percussion types 3 through 7 have no playback.

Type 1 holds a PCM sample and ends in `SCRS`. Its paragraph pointer has
the high byte at 13 and the low word at 14. Three 32-bit frame counts at
16, 20 and 24 give the length, loop start and exclusive loop end. Byte 30
must be zero. In byte 31, bit 0 enables looping, bit 1 selects stereo and
bit 2 selects 16-bit samples. Otherwise the data is mono or 8-bit,
respectively. A stereo sample stores its entire left channel first. The
decoder interleaves the channels and converts samples to signed 16-bit PCM.

### Patterns

A word gives the packed length including the word itself. Read 64 rows from
the rest of this block. Zero ends a row. The low five bits of each nonzero
token select a channel. Consume the following fields in bit order.

| Bit | Bytes | Meaning |
|----:|------:|---------|
| 5 | 2 | Note and instrument number |
| 6 | 1 | Volume 0 to 64, or pan 128 to 192 |
| 7 | 2 | Command number (1 to 26 for A to Z) and parameter |

The high note nibble gives the octave from 0 through 9. The low nibble
gives the semitone from 0 through 11. Note `FE` releases a voice and `FF`
leaves the note alone. Instrument 0 keeps the current instrument. Multiple
tokens can fill different fields of a single cell. A command outside 1
through 26 leaves the effect column empty. Its parameter does not update
effect memory.

### Commands

Parameters below use hexadecimal notation. A nonzero parameter updates the
channel's effect memory. D, E, F, I, J, K, L, N, P, R, S and W recall this
value on parameter zero. G, O and Q each keep a separate value. H and U
share a vibrato setting.

| Command | Action |
|---------|--------|
| Axx | Set ticks per row if nonzero |
| Bxx | Jump to order xx after this row |
| Cxy | Break to decimal row `10*x + y` in the next order, or the order selected by B. Rows above 63 become 0 |
| Dxy | Slide volume up with x or down with y. A trailing F gives a fine increase and a leading F a fine decrease |
| Exx, Fxx | Slide pitch down or up. Fx and Ex parameters give fine and extra fine slides |
| Gxx | Approach the target note without retriggering |
| Hxy, Uxy | Vibrato or fine vibrato with speed x and depth y |
| Ixy | Alternate x+1 ticks on and y+1 ticks off |
| Jxy | Cycle through the note, then x and y semitones above it |
| Kxy, Lxy | Combine D with the previous vibrato or portamento |
| Mxx, Nxy | Set or slide channel volume |
| Oxx | Start at frame `256 * xx` until the next instrument selection |
| Pxy, Xxx | Slide PCM pan left with x or right with y, or set it directly with X |
| Qxy | Retrigger every y ticks with volume adjustment x |
| Rxy | Tremolo with speed x and depth y |
| S1x, S2x | Select glissando or set finetune |
| S3x, S4x | Select vibrato or tremolo waveform |
| S8x | Set PCM pan |
| SB0, SBx | Mark a loop start or repeat from that row x times |
| SCx, SDx | Cut on tick x if x is positive, or delay the note until tick x |
| SEx | Extend the row by x row lengths |
| Txx | Set tempo for values of at least 32 decimal |
| Vxx, Wxy | Set or slide global volume |

Regular slides start on tick 1. Fine slides run only on tick 0. Fast volume
slides also run on tick 0 when the header flag is set or the creator word is
`1300` hex. The player ignores other commands. It does not emulate every
driver quirk. For example, portamento and retrigger work on AdLib voices.

## Timing

Each tick lasts `5 / (2 * tempo)` seconds. The decoder carries fractional
frames into the next tick and rescales the remainder on a tempo change.
Speed defaults to 6 if zero. Tempo defaults to 125 if below 32. Duration
uses the same row and tick processing as playback, including delays and
finite pattern loops.

## Playback

The tracker visualizer shows the original pattern channels, order list and
instrument bank. Channel settings 0 through 15 select PCM voices and 16
through 24 select OPL2 voices 0 through 8. Bit 7 disables a channel,
including its commands. Other assignments have no playback. When channels
share a voice, the rightmost populated note, instrument and volume fields
win independently. The rightmost channel supplies the command even if
empty. Voices run in ascending hardware order.

The decoder enables OPL waveform selection. At the default rate C4 has
period 1712 and sounds at about 262 Hz on OPL2. Pitch slides change the
period. Volume adds attenuation to the carrier and, in additive mode, the
modulator. PCM uses the same period to derive its sample rate, with linear
interpolation and independent stereo balance. A note release clears the FM
key bit or stops the sample immediately.

A backward or same-order jump marks a loop boundary and preserves voice
state. At the end of the order list playback reports the final tick, then
resets voices, speed, tempo and volume on the next step. This lets the
mixer finish the last tick of PCM.

## Metadata

The decoder reads the title, instrument names and sample filenames as
CP437. A blank title leaves the player free to use the filename. Track
information reports `OPL2` or `OPL2 + PCM`.

## Errors

- `error.NonOplS3m` indicates a missing active AdLib channel or patch.
- `error.UnsupportedS3mPacking` indicates a packed PCM sample.
- `error.InvalidS3m` covers invalid headers, counts, pointers, signatures,
  instrument types, sample sizes, loops, packed rows, note codes and order
  lists without a playable pattern.
