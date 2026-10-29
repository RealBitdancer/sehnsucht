# MKJamz

**Extensions** `.mkj` (case-insensitive)
**Chip** OPL2
**Module** `src/formats/mkj.zig`

An MKJamz song has one instrument and one sequence of notes and
commands per channel. Each channel keeps its own speed and octave.
The [playlist](../../playlists/mkj.m3u) contains seventeen songs,
including the five parts of Pieces 2.

The [AdPlug player](https://github.com/adplug/adplug/blob/master/src/mkj.cpp)
gives the instrument layout, note codes and register values.
[The Ultimate MKJ Player 2.0](https://www.infania.net/misc1/programmers_he2/files/program/basic/ultmkj.zip)
also implements command 250. Its DOS playback routine subtracts 300
from the parameter and writes the result to the feedback register.

## Identification

The first six bytes are the ASCII string `MKJamz`. A missing signature
declines the file. The version must be a finite positive number no
greater than 1.12.

## File layout

Numbers are little-endian. Each word occupies two bytes.

| Bytes | Field |
|------:|-------|
| 6 | Signature |
| 4 | Version as an IEEE 754 single |
| 2 | Channel count `C`, from 1 to 9 |
| `16 × C` | Instruments in channel order |
| 2 | Row count `R` |
| `2 × C` | Enable flags. A nonzero word enables the channel |
| `2 × R × C` | Interleaved channel words |
| `2 × R` | Unused space |

An instrument holds eight words. The first four supply the carrier
registers `20`, `40`, `60` and `80` in hex. The remaining four supply
the same registers for the modulator. Only the low byte of each word
reaches the chip.

## Decoding

Channel `n` starts at word `n`, counting from zero, and advances by
`C` words. Each channel has `R` words. A command parameter comes from
the next word in the same channel. The extra `R` words follow the grid.
Counting the row limit as a word offset would restart some channels
early. In `Bach`, for example, the end marker lies in row 455.

The initial octave is 4 and the initial delay is zero. The table uses
decimal codes.

| Word | Meaning |
|------|---------|
| 0 | Skip this word |
| 15, 17, 18, 20, 21 | A sharp, C sharp, D sharp, F sharp and G sharp respectively |
| ASCII `D`, `E`, `F`, `G`, `A`, `B` | Natural note in the current octave |
| ASCII `C` | C in the next octave |
| 250 | Set feedback and connection to the parameter minus 300 |
| 251 | End the song |
| 252 | Set the modulator waveform to the parameter minus 300 |
| 253 | Set the delay for subsequent notes |
| 254 | Set the octave from 0 to 7 |
| 255 | Wait for the given delay |

Commands 250 and 252 accept parameters from 300 to 555. Each gives
one register byte. For example, 314 sets feedback to 7 and selects FM
connection when used with command 250.

A note at zero delay remains pending. A subsequent wait holds it for
the given interval. A wait without a pending note gives a rest. Only
a positive delay advances time. Disabled channels contribute no events.

## Timing

The player runs at 100 Hz. A delay of `d` occupies the event tick and
`d` further ticks. Fractional frames carry over between ticks. The first
channel to reach 251 ends the pass. Without an end marker the longest
channel determines the duration. A shorter channel repeats its events
until the pass ends.

## Playback

The player enables waveform selection and loads the channel patches.
Each channel drives the OPL2 voice of the same number. At each timed
event the player releases the old note, applies feedback and waveform
changes and keys the new pitch if present. The F-numbers from C sharp through
the following C are 363, 385, 408, 432, 458, 485, 514, 544, 577, 611,
647 and 686. At the end of the pass the player releases the voices.
The next pass restores the initial instruments, feedback and waveforms.

The DOS player uses the same offset calculation for feedback and
waveform changes. Beyond channel 2 this can miss the intended OPL2
register. The decoder uses the channel number for `C0` and the
modulator offset for `E0`. On channel 4 the two writes go to `C4`
and `E9` respectively. Register numbers are in hex.

The tracker displays a column of timed events for each channel. Each
has its own cursor. `D` gives the delay, `F` the feedback register and
`W` the waveform. When both registers change, `T` combines the waveform
in the high byte and feedback in the low byte. The instrument bank shows
the initial two-operator patches.

## Metadata

The format contains no metadata. The filename supplies the title.

## Errors

The product `R × (C + 1)` must be between 1 and 32767 words.
Truncated fields give `InvalidMusicData`. Bad counts, note codes,
command parameters or an empty pass give `InvalidMkj`.
