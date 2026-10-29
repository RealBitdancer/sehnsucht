# Ultima VI

**Extensions** `.m` (case-insensitive)
**Chip** OPL2
**Module** `src/formats/u6m.zig`

Ultima VI stores its music as a compressed program for nine OPL2 voices.
The program defines instruments, calls phrases and sets a loop point.
The [playlist](../../playlists/u6m.m3u) contains twelve songs.

The [M format description](https://moddingwiki.shikadi.net/wiki/M_Format)
covers the file structure. The [AdPlug player](https://github.com/adplug/adplug/blob/master/src/u6m.cpp)
gives the pitch table and effect timing.

## Identification

[MusicV](wm.md) also uses `.m`. The player checks its `OPL3 DATA` signature
first. Ultima VI requires at least six bytes, a zero high word in the
unpacked size and an initial nine-bit LZW code of 256.

## File layout

The first four bytes give the unpacked size as a little-endian integer
from 1 to 65535. The rest of the file holds at most 65536 bytes of LZW
data. No companion file is needed.

Codes begin at nine bits, least significant bit first. Codes 0 through
255 are bytes, 256 clears the dictionary and 257 ends the stream. The
first free code is 258. The decoder adds the preceding string followed
by the first byte of the current string. A reference to the next free
code repeats the preceding string with its own first byte appended.
The code width grows at 512, 1024 and 2048 entries. A clear restores
nine bits. The output must fill the declared size exactly.

## Decoding

Commands begin at unpacked offset zero. The table gives opcodes in hex.
For commands `0n` through `7n`, `n` selects a voice from 0 to 8. Each
takes one byte. The instrument numbers also run from 0 to 8.

| Opcode | Action |
|--------|--------|
| `0n` | Set pitch with the key off |
| `1n` | Reset vibrato phase, release the key and strike the note |
| `2n` | Set pitch with the key on, preserving vibrato phase |
| `3n` | Set carrier attenuation and cancel any fade |
| `4n` | Set modulator attenuation |
| `5n` | Add a signed byte to the pitch word each tick. Zero stops the slide |
| `6n` | Set the vibrato limit in the high nibble and depth in the low nibble |
| `7n` | Load a previously defined instrument |
| `81` | Call a phrase. A nonzero repeat count precedes a little-endian 16-bit offset in the unpacked data |
| `82` | Wait for the next byte's tick count. Zero means one tick |
| `83` | Define an instrument from its number and eleven patch bytes |
| `85`, `86` | Fade out or in. The high nibble gives the channel and the low nibble plus one gives ticks per step |
| `E0` to `EF` | Set the loop point to the next byte in the main program |
| `F0` to `FF` | Repeat or return from a phrase. In the main program, end the pass |

An instrument holds five modulator bytes and five carrier bytes, in
register order `20`, `40`, `60`, `80`, `E0`. The last byte sets feedback
and connection in `C0`. All register numbers are hexadecimal.

The high three bits of a pitch byte give the block. The low five select
an F-number. Indices 24 through 31 give zero.

| First index | Eight consecutive F-numbers |
|------------:|-----------------------------|
| 0 | 0, 344, 386, 432, 460, 515, 577, 646 |
| 8 | 0, 362, 406, 455, 484, 542, 607, 680 |
| 16 | 0, 327, 366, 410, 437, 489, 548, 614 |

## Timing

The player runs at 60 Hz. Each tick executes commands up to a wait,
counts off one tick of that wait and updates the voices. Duration is
the sum of waits through the first pass. Fractional audio frames carry
over between ticks and across the loop.

## Playback

The player enables waveform selection. Each voice drives the OPL2
channel of the same number. A slide takes precedence over vibrato.
Vibrato moves one step per tick between zero and the limit. The pitch
offset is the depth times the difference between the current step and
half the limit rounded down. A fade changes carrier attenuation by one
at each interval and stops at 0 or 63.

The decoder expands phrase calls once at load time. At the end of a
pass the player resumes at the last loop point, or at the beginning
if none was set. Instrument and voice state carry over. The stream
visualizer shows the chip activity and the loop offset in unpacked bytes.

## Metadata

The format contains no metadata. The filename supplies the title.

## Errors

An invalid compressed stream, opcode, voice, instrument or call gives
`InvalidU6m`. A loop must contain a wait. The decoder limits the program
to 32 nested calls, 4096 commands between waits, 1048576 commands per
pass and 262144 stored events. These limits bound recursive calls and
repetitions in damaged files.
