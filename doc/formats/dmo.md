# Twin TrackPlayer

**Extensions** `.dmo`
**Chip** OPL2
**Module** `src/formats/dmo.zig`

TwinTeam's TrackPlayer stores a song in encrypted, compressed blocks.
The song has its own header and instrument records. Its patterns and
commands follow [Scream Tracker 3](s3m.md). The
[playlist](../../playlists/dmo.m3u) contains 26 modules by Benjamin Gerardin.

The [AdPlug DMO loader](https://github.com/adplug/adplug/blob/master/src/dmo.cpp)
describes the cipher, compression and module layout.

## Identification

The first 12 bytes supply a seed and a check word. The decoder declines
a shorter file or a failed check. The first 22 bytes after decryption
and decompression must read `TwinTeam Module File\r\n`.

## File layout

Integers are little-endian. Offsets are decimal. The input file and
the unpacked data each have a 16 MiB limit.

| Offset | Bytes | Field |
|-------:|------:|-------|
| 0 | 4 | Initial seed |
| 4 | 2 | Round count minus one |
| 6 | 4 | XOR mask |
| 10 | 2 | Check word |
| 12 | variable | Encrypted block count, size table and blocks |
| End | 4 | Optional unencrypted checksum |

The first decrypted word gives the number of blocks. One word per
block gives its packed size, including the two bytes at the start of
the block that hold its unpacked size. Each block produces 1 to 8192
bytes. The checksum, when present, is the sum of the decrypted bytes
from the block count through the last packed block.

## Decoding

### Cipher

Each call to `next(n)` replaces the 32-bit seed with
`seed * 0x08088405 + 1`, keeping the low 32 bits. It returns the
high 32 bits of the product of the new seed and `n`.

1. Starting with the initial seed, add up one result of `next(65535)`
   per round.
2. XOR the sum with the mask and use it as the new seed.
3. Compare the next result of `next(65535)` with the check word.
4. XOR each encrypted byte with a fresh result of `next(256)`.

### Blocks

Read each token from left to right, high bit first. A letter repeated
across a byte boundary denotes one number. Copy from the output of the
current block first, then append the literal bytes from the input.

| Token bits | Distance | Bytes to copy | Literal bytes |
|------------|---------:|--------------:|--------------:|
| `00xxxxxx` | | 0 | x + 1 |
| `01xxxxxx xxxyyyyy` | x + 1 | y + 3 | 0 |
| `10xxxxxx xyyyzzzz` | x + 1 | y + 3 | z |
| `11xxxxxx xxxxxxxy yyyyzzzz` | x | y + 4 | z |

A copy must start in bytes already written. It runs forward and can
read bytes written by the same token. The final token must exhaust the
input and produce exactly the declared length. Join the unpacked blocks
in file order.

### Module

| Offset | Bytes | Field |
|-------:|------:|-------|
| 0 | 22 | Signature |
| 22 | 28 | Song title |
| 50 | 2 | Unused |
| 52 | 6 | Order, instrument and pattern counts, one word each |
| 58 | 2 | Channel count, ignored |
| 60 | 4 | Speed and tempo, one word each |
| 64 | 32 | Pan settings, ignored |
| 96 | 256 | Order list |
| 352 | 200 | 100 pattern sizes in bytes, one word each |
| 552 | 47 each | Instrument records |
| After instruments | variable | Packed patterns in numerical order |

There are 1 to 255 orders, 1 to 99 instruments and 1 to 99 patterns.
Read only the declared orders. A byte below the pattern count selects
that pattern. A value of 255 ends the list. Other values skip an order.
At least one order must select a pattern before the end.

Each instrument has a 28-byte name, a volume byte, a disk byte, a
32-bit C4 rate, a type byte and 12 bytes of patch data. Type 2 supplies
an AdLib patch. The first ten patch bytes hold pairs of modulator and
carrier values for registers `20`, `40`, `60`, `80` and `E0` (hex).
The next byte supplies feedback and connection. The last byte is unused.
Volume stops at 64 and a zero rate selects 8363 Hz. Types 0 and 255 mark
empty slots. The bank must contain at least one type 2 instrument.

Each pattern begins directly with [S3M row tokens](s3m.md#patterns).
Its size comes from the table at 352. Read 64 rows, then skip any
remaining bytes in that pattern. Instrument numbers start at 1.

## Timing

Speed and tempo must fit in one byte. A speed of zero gives six ticks
per row. A tempo below 32 selects 125. A tick lasts `5 / (2 * tempo)`
seconds. The S3M player carries fractional frames between ticks.
Duration follows the same rows and commands as playback.

## Playback

Channels 0 through 8 drive OPL2 voices 0 through 8. The player ignores
higher channels. Global volume starts at 64. The player enables waveform
selection and applies [S3M commands](s3m.md#commands) with regular
volume slides starting on tick 1. The tracker shows the nine channels,
orders, patterns and instrument bank.

A jump to the same or an earlier order marks a loop and preserves voice
state. At the end of the list the player returns to the first playable
order and resets the voices, speed, tempo and volume on the next tick.

## Metadata

The title and instrument names use CP437. Text ends at the first zero.
A blank title leaves the filename as the display title. The module
has no artist field.

## Errors

After the key check, an invalid block, checksum, signature, count,
timing value, instrument type, order list or packed pattern gives
`error.InvalidDmo`. A file can end at the last packed block or after
the four checksum bytes.
