# Adlib Tracker 1.0

**Extensions:** `.sng` (case-insensitive)
**Chip:** OPL2, nine melodic channels
**Module:** `src/formats/adtrack.zig`
**Companion:** a 468-byte `.ins` instrument file

Adlib Tracker 1.0 saves a `.sng` as nine columns of note text, 1000 rows
each, and keeps the instruments in a separate `.ins` of the same name. There
is no header and no effects. A row with no note releases the previous one.

SNGPlay and Faust use the same extension. SNGPlay claims `ObsM` and Faust
claims `FMC!`. This decoder claims a file only when every one of its 9000
records is a note, a blank, or a key off, and the file is exactly 36000
bytes.

External reference:
[AdPlug Adlib Tracker loader](https://github.com/adplug/adplug/blob/master/src/adtrack.cpp).

## Identification

The decoder checks all 9000 records in a 36000-byte song. Each record
must start with a note letter from `A` to `G` or two zero bytes. Two zeros
release the key. A `#` in the second byte raises `C`, `D`, `F`, `G`, or `A`
by a semitone. The decoder ignores other characters after a note letter.
The third byte gives the octave.

The instrument file is requested as `adtrack.instruments`. The candidates
are the song's name with `.ins` and with `.INS`, beside the song.

## File layout

The song is 1000 rows of nine records, by row and then channel. A record is
four bytes: the note letter, an optional sharp, the octave, and one unused
byte. A blank record is a key off, so a rest releases the channel.

```text
C  C# D  D# E  F  F# G  G# A  A# B
1  2  3  4  5  6  7  8  9  10 11 12
```

The played note is that semitone plus `octave × 12`. There is one pattern
and one order entry, pattern 0.

The instrument file holds nine 52-byte instruments. Each has a modulator
and a carrier. Each operator uses thirteen little-endian 16-bit fields
in the order tremolo, vibrato, sustain sound, KSR, multiplier, KSL, level,
attack, decay, release, sustain, feedback, and waveform. The carrier sets
the channel feedback. The connection bit stays clear, so every instrument
uses FM. The original tracker adds one to the stored multiplier. The
player does the same and keeps the low eight bits of the sum.

## Decoding

There are no effects. Each channel plays its own instrument for the whole
song, instrument 1 on channel 0 through instrument 9 on channel 8. A note
strikes without first clearing `0xB0`, which is the tracker's key-on
behavior. The registers, the frequency, and the volumes are still written.
The F-number table puts C at 340. Volumes are the plain amplitudes,
`63 - (level & 63)`.

## Timing

The tick rate is fixed at 18.2 Hz. The speed is fixed at 3, so each row
lasts three ticks and the song lasts 3000 ticks. The row after 999 ends the
order, continues at position 0, and marks a song boundary.

The shared Protracker player measures the duration by following rows
through the first song boundary. It uses the decoded tracks and skips
the register writes.

## Playback

Initialization writes `0x01 = 0x20`. The tracker visualizer shows nine
channels of 1000 rows, with a note column only. Channel heads use the
F-number table where C is 340. The order view has the one pattern entry.
The instrument bank lists the nine instruments and hides an all-zero patch.
The playhead reports order, row, pattern, speed, and the last struck
instrument. Its rate field stays 0, which is this fixed 18.2 Hz clock.

The source loops, so single-file playback repeats.

## Metadata

The format has no title, author, or instrument names. The file name is the
title.

## Errors

| Condition | Result |
|-----------|--------|
| A length other than 36000, or a record that is not a note or a blank | Decline (`null`) |
| No instrument file | `MissingResource` |
| An instrument file whose length differs from 468 bytes | `InvalidAdtrackBank` |
| No pattern reachable from order position 0 | `InvalidAdtrack` |

AdPlug's loader also asks for 18.2 Hz, despite storing a tempo of 120.
Register writes match its capture of `SONG1.sng` with `SONG1.ins` tick for
tick.
