# Note Sequencer (SOP)

**Extensions** `.sop`
**Chip** OPL3 with optional PCM
**Module** `src/formats/sop.zig`

Lee Ho Bum's Note Sequencer records a stream of timed events for each
voice and a control track for the whole song. The decoder reads versions
0.1 and 0.2. The sequence view shows note durations, instrument changes,
controls and the active voices.

[ModdingWiki's SOP description](https://moddingwiki.shikadi.net/wiki/SOP_Format)
covers version 0.1. The
[AdPlug SOP player](https://github.com/adplug/adplug/blob/master/src/sop.cpp)
also reads version 0.2 and includes Park Jeenhong's OPL3 driver.

## Identification

The 76-byte header begins with `sopepos`, a zero major version, a minor
version of 1 or 2 and a zero pad byte. The decoder uses the embedded
filename when the title is empty or starts with a control character.

## File layout

All multibyte integers are little-endian.

| Offset | Bytes | Field |
| ---: | ---: | --- |
| 10 | 13 | Filename |
| 23 | 31 | Title |
| 54 | 2 | Rhythm flag and a zero pad byte |
| 56 | 2 | Ticks per beat and a zero pad byte |
| 58 | 1 | Beats per measure |
| 59 | 1 | Initial tempo in beats per minute, with 0 for 120 |
| 60 | 13 | Comment |
| 73 | 1 | Voice tracks, 1 to 24 |
| 74 | 1 | Instrument slots, 1 to 128 |
| 75 | 1 | Zero |

A mode byte for each voice track precedes the instrument bank. Every
instrument has a type byte, an eight-byte short name and a 19-byte long
name. The instrument view uses the short name if the long name is empty.

A pair of operators takes 11 bytes. The first five hold the modulator's
characteristics, level, attack and decay, sustain and release, and
waveform. The connection and feedback byte follows. The last five bytes
describe the carrier. A type 0 instrument holds two such pairs. Type 1
and drum types 6 through 10 each hold one. Type 12 leaves the slot empty
and takes no further bytes.

The first two tracks in `ending.sop` have notes but no instrument changes.
The player starts such tracks with slot 0, the piano in that song. An
out-of-range instrument change leaves the current instrument in place.

Type 11 in version 0.2 carries a 19-byte sample header followed by the
sample. The player accepts signed 8-bit mono data. The byte count is at
offset 4 in that header and the rate in hertz is at offset 8. This
interpretation comes from `ending.sop`. A note plays the sample once at
its stored rate. The player stops it at note release if it is still
playing. Sample pitch changes and loops have no established encoding.

## Decoding

### Voices

Track numbers start at zero. Tracks 0 through 8 address the first OPL3
bank. Tracks 11 through 19 address the second. In rhythm mode, tracks 6
through 10 play bass drum, snare, tom, cymbal and hi-hat. The last two
share OPL channels 8 and 7. In melodic mode those two tracks are idle.
Tracks 20 through 23 play samples.

Bit 0 of a mode byte selects a four-operator pair on tracks 0 through 2
and 11 through 13. The other half of each pair is three channels higher.
The paired track owns both halves. The track mode determines which
operators feed the output, even when the instrument has a different
operator count. Only those operators follow the track volume.

### Events

Each voice track and the final control track begin with a 16-bit event
count and a 32-bit byte count. The decoder checks both. Every event has
a 16-bit delay in ticks, an opcode and a value byte. Notes add a 16-bit
duration in ticks.

| Code | Track | Action |
| ---: | --- | --- |
| 1 | Either | Special event, retained for display |
| 2 | Voice | Sound a note for its stated duration |
| 3 | Control | Set the tempo in beats per minute |
| 4 | Voice | Set the volume from 0 to 127 |
| 5 | Voice | Bend the pitch, with 100 at the center |
| 6 | Voice | Select an instrument by its zero-based slot |
| 7 | Voice | Select a speaker position |
| 8 | Control | Set the master volume from 0 to 127 |

Version 0.1 uses 2, 1 and 0 for left, center and right. Version 0.2 uses
0, 64 and 128. The pitch table divides each semitone into 32 steps. A
bend of 100 units moves the pitch by one semitone.

## Timing

The decoder merges the tracks by absolute tick. Events at the same tick
keep their file order, so the control track comes last. Note releases
precede new notes at the same tick. A new melodic note that starts before
the previous one ends changes pitch without restarting the envelope.
The player advances to the next event or release and carries the fractional
frame into the next interval.
This keeps a sustained note in time when the tempo changes. One tick
after the last event or release completes a pass.

## Playback

The sequence view shows notes, their lengths and volume, and the control
track. The instrument bank lists two-operator and four-operator patches
and the size and rate of each sample. The next pass starts at tick zero
with the original tempo and a fresh set of voices.

## Metadata

The player reads the title, filename and instrument names as CP437.
It reports `OPL3 + PCM` when the song has both a sample track and a sample
in the instrument bank.

## Errors

The decoder declines files without the signature. It rejects unsupported
versions, invalid counts, zero ticks per beat or beats per measure, unknown
event codes, incomplete records and songs with no events.
