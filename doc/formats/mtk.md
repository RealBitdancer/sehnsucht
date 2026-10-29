# MPU-401 Trakker

**Extensions** `.mtk`
**Chip** OPL2
**Module** `src/formats/mtk.zig`

MPU-401 Trakker stores nine channels of music, a bank of 128 instruments
and a list of patterns. Its instruments and two-byte cells are close enough
to [HSC](hsc.md) for the two formats to share a player. MTK has its own
compression, text fields, pitch numbering and order list.

The [AdPlug MTK loader](https://github.com/adplug/adplug/blob/master/src/mtk.cpp)
describes the compressed stream. Its
[HSC player](https://github.com/adplug/adplug/blob/master/src/hsc.cpp)
also handles MTK pitch numbering.

## Identification

The first 18 bytes must be `mpu401tr\x92kk\xeer@data`. The next two
little-endian words hold a checksum and the unpacked size. The decoder
checks the size and the compressed stream. It does not verify the checksum.

## File layout

The compressed data begins at byte 22. Offsets in the table refer to the
unpacked data.

| Offset | Bytes | Field |
|-------:|------:|-------|
| 0 | 34 | Title |
| 34 | 34 | Composer |
| 68 | 4352 | 128 instrument names |
| 4420 | 1536 | 128 HSC instruments of 12 bytes each |
| 5956 | 128 | Pattern order |
| 6084 | 1 | Unused |
| 6085 | 1152 each | One to 50 patterns of 64 rows |

## Decoding

Each little-endian control word describes up to 16 tokens, highest bit
first. A clear bit copies the next byte literally. A set bit introduces
a command byte. Let `h` and `l` be its high and low nibbles. In the table,
`x` and `y` are additional bytes read in that order.

| h | Action |
|---|--------|
| 0 | Write byte `x` a total of `3 + l` times |
| 1 | Write byte `y` a total of `19 + l + 16*x` times |
| 2 | Copy `16 + y` bytes from `3 + l + 16*x` bytes back |
| 3 through 15 | Copy `h` bytes from `3 + l + 16*x` bytes back |

Copies run forward. The source can reach bytes written by the same
command. The last token must finish the output and consume the input.

A row holds one cell per channel. The first byte is the note. Zero leaves
the current note alone. Values 2 through 96 play pitches starting at C
in octave 0. A set high bit selects the instrument in the low seven bits
of the second byte. Other note values release the key. On a cell without
an instrument change the second byte holds an [HSC effect](hsc.md).

## Timing

The HSC clock runs at 18.2 Hz and carries fractional sample frames between
ticks. The initial speed is two ticks per row. Duration covers one pass
to the first song boundary.

## Playback

The player starts channels 0 through 8 on the corresponding instruments.
It corrects the key scaling bits on both operators, including the modulator
of an FM patch. The upper nibble of the final instrument byte gives the
slide. The tracker shows the patterns, orders, names and instrument patches.

An order below 128 selects a pattern. A byte from `80` through `FE` hex
jumps to the slot in its low seven bits. A jump marks a song boundary.
The byte `FF` and the end of slot 127 return to slot 0. MTK retains all
128 slots, so a jump beyond the 51 slots of an HSC song still works.

## Metadata

Each text field starts with a length, followed by up to 33 bytes of CP437
text. The composer supplies the artist name. A blank title leaves the
filename as the display title.

## Errors

A different signature declines the file. A short header, incomplete pattern,
invalid run, out-of-range copy, trailing data, excessive name length or
invalid order reference gives `InvalidMtk`. The first order and each
reachable jump destination must select a stored pattern. The loader
checks the orders after a forward jump and ignores the slots it skips.
