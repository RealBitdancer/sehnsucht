# AdLib MUS / IMPlay

**Extensions:** `.mus`, `.mdy`, `.ims` (case-insensitive)
**Chip:** OPL2, nine melodic voices or six melodic voices and five drums
**Module:** `src/formats/mus.zig`

Ad Lib Inc.'s MIDI song format. A 70-byte header precedes a MIDI-style event
stream whose program numbers index a companion SND timbre bank. Ad Lib's
programmer's guide shipped `CONVERT.EXE` to make these songs from Visual
Composer ROL files and `PLAY.EXE` to play them. Kung Fu Louie and Vinyl
Goddess From Mars use it. IMPlay songs (`.ims`), common in Korean DOS games,
keep the layout, append a table of timbre names, and take the timbres from
BNK banks. `.mdy` files use the plain MUS layout.

External reference:
[AdLib MIDI Format](https://moddingwiki.shikadi.net/wiki/AdLib_MIDI_Format)
and [IMS Format](https://moddingwiki.shikadi.net/wiki/IMS_Format) on
ModdingWiki, and the
[AdPlug MUS player](https://github.com/adplug/adplug/blob/master/src/mus.cpp).

## Identification

The decoder claims a file whose header has version 1.0, a tune ID of 0,
nonzero ticks per beat, beats per measure, total ticks, and command count,
and a nonzero music data size that fits in the file. Other files are
declined. That includes id Software's MUS (`MUS` followed by `1A`), which
shares the extension. A claimed header with a basic tempo of 0 is
`InvalidMus`.

A song is an IMPlay song when the four bytes after its music data start with
the signature `77 77`. The extension only picks the label (`MUS`, `MDY`, or
`IMS`).

## File layout

All values are little-endian.

| Offset | Size | Field |
|-------:|-----:|-------|
| 0 | 1 | Major version, 1 |
| 1 | 1 | Minor version, 0 |
| 2 | 4 | Tune ID, 0 |
| 6 | 30 | Title, NUL padded |
| 36 | 1 | Ticks per beat |
| 37 | 1 | Beats per measure |
| 38 | 4 | Total ticks |
| 42 | 4 | Music data size |
| 46 | 4 | Command count |
| 50 | 8 | Unused |
| 58 | 1 | Sound mode: 0 melodic, any other value rhythm |
| 59 | 1 | Pitch bend range in semitones |
| 60 | 2 | Basic tempo in beats per minute |
| 62 | 8 | Unused |
| 70 | size | Music data |

An IMPlay song continues after the music data:

| Size | Field |
|-----:|-------|
| 2 | Signature `77 77` |
| 2 | Timbre count |
| 9 × count | Timbre names, eight characters and a NUL |

Playback uses the ticks per beat, sound mode, pitch bend range, and basic
tempo. Beats per measure, total ticks, and command count only take part in
identification.

## Timbre banks

Every bank is optional. Without one, the melodic voices play a built-in piano
and rhythm mode adds a built-in drum kit.

MUS and MDY songs request `mus.timbres`. The candidates are `<stem>.snd`,
`<stem>.SND`, `<stem>.tim`, `<stem>.TIM`, `<stem>.tbr`, and `<stem>.TBR`,
followed by the same six with the stem `timbres`, all beside the song. The
first candidate that can be read is used.

An SND bank
([AdLib Timbre Bank Format](https://moddingwiki.shikadi.net/wiki/AdLib_Timbre_Bank_Format))
starts with version 1.0 in two bytes, a 16-bit timbre count, and the 16-bit
offset of the records, which must be `6 + 9 × count`. Nine-byte names follow,
then one 56-byte record per timbre: 28 16-bit parameters, of which the
decoder keeps the low bytes. A program change selects a timbre by index.

IMPlay songs request three BNK banks. Each timbre name is looked up in this
order, ignoring ASCII case, and the first bank that holds it supplies the
patch:

| Resource | Candidates |
|----------|------------|
| `mus.song_bank` | `<stem>.bnk`, `<stem>.BNK` |
| `mus.implay_bank` | `implay.bnk`, `IMPLAY.BNK` |
| `mus.standard_bank` | `standard.bnk`, `STANDARD.BNK` |

A program change in an IMPlay song selects from the song's own name table.
The program number occupies one byte, so the player looks up at most the
first 256 names. The file must still contain the full declared table.
The BNK layout
([AdLib Instrument Bank Format](https://moddingwiki.shikadi.net/wiki/AdLib_Instrument_Bank_Format))
is the one ROL uses. `ADLIB-` sits at offset 2, the instrument count at
offset 10, and the 32-bit offsets of the name and record tables at 12 and
16. A name entry takes 12 bytes: a 16-bit record index, a used flag, and a
nine-byte name. Entries whose used flag is 0 never match. A record takes 30
bytes, two bytes of rhythm settings followed by the same 28 parameters as
SND.

The 28 parameters hold the modulator, then the carrier, thirteen each: key
scale level, multiplier, feedback, attack, sustain level, sustaining flag,
decay, release, output level, tremolo, vibrato, key scale rate, and
connection. The modulator and carrier waveforms close the list. A patch takes
its feedback from the modulator's feedback field. A modulator connection of 0
selects additive synthesis and any other value selects FM.

## Decoding

The loader turns the music data into a tick-stamped event list before
playback.

The first event follows a delay. After every later event, a `00` byte starts
the next event in the same tick, and any other byte begins a delay. A delay
counts 240 ticks for each `F8` byte and then adds the value of the next byte.
A delay longer than ten seconds at the tempo in effect is cut to ten seconds.

Events use MIDI status bytes with running status. Channels above the voice
count (9 in melodic mode, 11 in rhythm mode) are dropped.

| Status | Data | Meaning |
|--------|------|---------|
| `8n` | key, velocity | Note off. In an IMPlay song a nonzero velocity then strikes the key again at that velocity |
| `9n` | key, velocity | Note on. Velocity 0 is a note off |
| `An` | volume | Voice volume |
| `Bn` | 2 bytes | Ignored |
| `Cn` | program | Timbre change |
| `Dn` | 1 byte | Ignored |
| `En` | LSB, MSB | Pitch bend, 14 bits centred on `0x2000` |
| `F0` | up to `F7` | SysEx. `F0 7F 00 i f F7` changes the tempo. Others are skipped |
| `FC` | none | End of song |

Velocities and volumes above 127 are capped. Any other status byte is a sync
error. The parser then skips to the next byte with bit 7 set and reads it as
the following delay. When the byte after it is `F8`, the delay starts there
instead. A short event or a SysEx without `F7` ends the song. Only a complete
six-byte tempo message changes the clock. A shorter or longer message
ending in `F7` leaves the clock alone.

### Voices

Melodic mode plays MIDI channels 0 to 8 on OPL voices 0 to 8. Rhythm mode
plays channels 0 to 5 as melodic voices and channels 6 to 10 as the bass drum,
snare, tom, cymbal, and hi-hat. Rhythm mode sets bit 5 of `0xBD` at the start
and tunes the tom voice to note 24 and the snare voice to note 31.

A melodic note sounds at `key - 12` plus the bend's whole semitones, clamped
to 0 through 95. The block is that note divided by 12. The F-number comes
from a table of 25 rows, one per twenty-fifth of a semitone, built with the
formula of Ad Lib's driver. A pitch bend selects the row and the semitone
offset:

```text
step  = (value - 0x2000) * range * 25 / 0x2000, rounded down
semis = floor(step / 25)
fine  = step mod 25
```

`range` is the header's pitch bend range clamped to 1 through 12. Bends on
drum channels are ignored.

A drum note clears the drum's `0xBD` bit, writes `0xBD`, and sets the bit
again. A drum note off only clears it. A bass drum note also sets the pitch
of voice 6. A tom note sets the pitch of voice 8 and puts the snare voice
seven semitones above it. The snare, cymbal, and hi-hat keep the pitch the
tom last gave their voices.

Velocity and `An` set the voice volume from 0 to 127. Only the carrier
follows it. The modulator keeps its patch level. The snare, tom, cymbal, and
hi-hat use a single operator, which takes the volume. The written attenuation
is:

```text
attenuation = 63 - ((63 - patch_level) * volume + 63) / 127
```

A program change in a song with a bank selects that timbre. An index past the
bank, or an IMPlay name that no bank holds, restores the voice's built-in
patch. In a song without a bank, program changes are ignored.

## Timing

The clock runs at `tempo * ticks_per_beat / 60` Hz, with the fractional frame
carried between steps. The tempo starts at the header's basic tempo. A tempo
SysEx sets:

```text
tempo = basic * i + basic * f / 128
```

The result is truncated to 16 bits, and a result of 0 restores the basic
tempo. The carried fraction is rescaled when the tempo changes.

The first delay plays one tick shorter than written, so a first delay of 0 or
1 starts at once. A pass ends at the tick of the stop byte, or where the
music data runs out, trailing delay included. Playback then returns to the
first event and reports a song boundary. On the next pass the first event
waits its full delay. Tempo, timbres, volumes, and voice state carry over, as
in AdPlug. Duration is one pass, summed from the event list with every tempo
change applied. A run of events on one tick yields after 4096 events and
continues on the next step.

## Playback

The sequence visualizer shows one track per voice, nine in melodic mode and
eleven in rhythm mode. Drum tracks carry the drum names. The event list holds
notes, releases, volumes (shown as controller 7), program changes, pitch
bends, and tempo changes. Tempo changes belong to no track. Channel slots show
the program, last key, bend, and whether the voice sounds.

The instrument bank lists the song's timbres, then `Default piano`, then in
rhythm mode the five default drums. A voice that has received no program
points at its built-in entry. An IMPlay timbre that no bank holds is listed
by name with an empty patch. The source loops, so single-file playback
repeats.

## Metadata

The title is the only text field. MUS and MDY titles are CP437. IMPlay titles
are Johab, the Korean double-byte encoding. ASCII bytes pass through. A byte
pair whose first byte has bit 7 set is read as a big-endian 16-bit code. Its
low fifteen bits hold three five-bit fields that select the initial, medial,
and final jamo of a Hangul syllable.

```text
syllable = 0xAC00 + (initial * 21 + medial) * 28 + final
```

Initial codes 2 to 20 map to 0 to 18. Medial codes 3 to 7, 10 to 15, 18 to
23, and 26 to 29 map to 0 to 20 in that order. Final codes 1 to 17 map to 0
to 16 and codes 19 to 29 to 17 to 27. Other pairs, among them Johab's symbol
and Hanja rows, become U+FFFD. Trailing spaces are removed, and an empty
title leaves the file name. The format has no artist field.

## Errors

| Condition | Result |
|-----------|--------|
| Short header, wrong version, or data size past the end of the file | Decline (`null`) |
| Basic tempo of 0 | `InvalidMus` |
| SND bank with a wrong version, record offset, or size | `InvalidMusBank` |
| BNK bank without `ADLIB-`, with a name table past the end, or with a matching record past the end | `InvalidMusBank` |
| No bank | Built-in patches |

AdPlug skips a bank it cannot parse and tries the next candidate. sehnsucht
stops at the first bank it can read and reports `InvalidMusBank` when that
bank is malformed.

An IMPlay signature whose name table runs past the end of the file is ignored
for timbres. The song then requests an SND bank as a MUS song would, and it
keeps the IMPlay note-off rule and the Johab title.
