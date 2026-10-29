# Easy AdLib (BMF)

**Extensions** `.bmf`, `.xad`
**Chip** OPL2
**Module** `src/formats/bmf.zig`

Easy AdLib, also called FMPlay, stores a separate event stream for each of
nine OPL2 channels. The tracker view gives each channel its own cursor. A
delay or a repeat on one channel leaves the other eight free to advance.

The [FMPlay entry in the AdLib file formats library](https://adplug.github.io/library/entry/FMPlay.html)
identifies the tracker. The playback references are the
[AdPlug BMF player](https://github.com/adplug/adplug/blob/master/src/bmf.cpp)
and its [XAD reader](https://github.com/adplug/adplug/blob/master/src/xad.cpp).

## Identification

A standalone song begins with `BMF1.1` or `BMF1.2`. The same song can follow
an 80-byte XAD header. The header starts with `XAD!` and its little-endian
word at byte 76 must be 4. Other XAD types go back to the format registry.
BMF 0.9b has no signature and needs the XAD header for identification.

## File layout

| Version | Timer | Initial speed | Title and author |
| --- | --- | --- | --- |
| 0.9b | 18.2 Hz | First byte divided by three, rounded down | Two 36-byte fields at XAD offsets 4 and 40 |
| 1.1 | 68.5 Hz | Byte after the author | Two NUL-terminated strings after the signature |
| 1.2 | 70 Hz | Byte after the author | Same as 1.1 |

Speed counts timer ticks per row. A zero speed means 256 ticks. Version
1.1 uses a separate tuning table. Its first C has an F-number of 345. The
other two versions use 343.

Versions 1.1 and 1.2 store a 32-bit big-endian instrument mask after the
speed byte. Bit 31 selects slot 0. Each set bit adds an 11-byte name and
13 register values. A second mask selects channel streams in the same
order, starting at bit 31.

Version 0.9b has a six-byte header. Byte 5 gives the number of consecutive
channel streams. The instrument table occupies 32 records of 15 bytes
each. A record holds a slot number, a spare byte and the 13 values. A
slot number above 31 ends the list. Streams begin after the full table.

The instrument values for channel 0 go to registers `20 23 40 43 60 63 80
83 A0 B0 C0 E0 E3` in hexadecimal. The two frequency bytes take effect
even on a row with no note.

## Decoding

The low seven bits of an event give its note. Zero leaves the current
note alone. A note value of 127 releases it. Version 1.1 releases the note
for any value above 96.

A set high bit introduces a command byte. If that byte also has its high
bit set, its low six bits give the number of extra rows to wait and bit 6
indicates whether another command byte follows.

| Hex command | Meaning |
| --- | --- |
| `20` through `3F` | Select instrument 0 through 31 |
| `40` through `7F` | Set carrier volume 0 through 63 |
| `01` | Set modulator volume from the next byte in version 1.2 |
| `04` | Change the speed of all channels in version 1.2 |
| `05`, `06` | Set carrier volume from the next byte in version 1.2 |

Version 1.2 commands `02` and `03` consume one argument each. Their effect
is unknown. The decoder uses one OPL2 for both output ports.

At an event boundary, `FC` and a count begin a repeat, `7D` closes it and
`FE` ends the channel. A stream can hold up to 65,535 events. The decoder
stores a repeat target on the last event of the section, so the repeat
count costs no extra rows. Version 0.9b uses the low seven bits of the
count. Versions 1.1 and 1.2 use the low six. Like AdPlug, the player
counts additional passes in a byte. A masked count of zero therefore
plays the section 256 times. Empty, nested and unmatched repeats are errors.

## Timing

At each row the player advances each channel whose delay has elapsed.
The last speed command on that row determines its duration. The player
converts ticks to frames at the version's timer rate and carries the
fraction into the next row.

## Playback

The tracker shows modulator volume as `M`, speed as `S` and the number of
additional passes as `L`. The delay column counts extra rows. Playback
ends when all channels have exhausted their events and delays. The next
pass starts with the original speed and empty channel state.

## Metadata

Title, author and instrument names use CP437. The player keeps up to
128 bytes each for the title and author. A missing title leaves the
filename as the display title.

## Errors

The decoder declines other XAD types. It rejects unknown BMF versions,
truncated records, invalid repeats and songs with no events.
