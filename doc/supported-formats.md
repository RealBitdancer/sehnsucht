# Supported formats

The player registers forty-four format families for OPL2 and OPL3 playback.
Aliases and compressed wrappers appear separately where their names matter.

| Format | Extensions / paths | Visualizer | Notes |
|--------|--------------------|------------|--------|
| AdLib MUS | `.mus`, `.mdy` | sequence | Ad Lib MIDI songs. Optional SND timbre bank |
| AdLib Tracker II | `.a2m`, `.a2t` | tracker | Versions 1 through 14. A2T omits names and other text metadata |
| ADL | `.adl` | sequence | Westwood AdLib archives. `,` / `.` and `--track` select a program |
| Adlib Tracker 1.0 | `.sng` | tracker | 1000 rows of note text. Requires a matching `.ins` |
| AMUSIC | `.amd` | tracker | AMUSIC Adlib Tracker by Elyssis, packed and unpacked |
| AudioT | `AUDIOT.*` / `AUDIO.*` / `AUDIOHED.*` | stream | Muse IMF archives. Huffman `AUDIO.*` needs `AUDIODCT.*` |
| BAM | `.bam` | sequence | Bob's Adlib Music (`CBMF`) at 25 Hz |
| Beni Tracker | `.pis` | tracker | Versions 1.3 and 1.8 with independent patterns for nine voices |
| BoomTracker | `.cff` | tracker | CUD-FM modules, packed or plain |
| CMF | `.cmf` | sequence | Creative Music File |
| DeFy Adlib Tracker | `.dtm` | tracker | `DeFy DTM ` version `0x10`. Other `.dtm` files are not claimed |
| Digital-FM | `.dfm` | tracker | `DFM` version 0 or 1, fixed 125 Hz |
| DRO | `.dro` | stream | DOSBox Raw OPL v1 / early header / v2 |
| Easy AdLib | `.bmf`, `.xad` | tracker | BMF 1.1 and 1.2, plus 0.9b in XAD type 4 |
| EdLib D00 | `.d00` | sequence | EdLib packed modules, versions 0 to 4. `,` / `.` and `--track` select a subsong |
| Faust Music Creator | `.sng` | tracker | `FMC!` signature. Up to nine channels |
| FM-Kingtracker | `.fmk` | tracker | OPL2 and OPL3, including stereo and four-operator voices |
| GOT | `.got`, `SONG1`..`SONG4` / `SONG21`..`SONG25` / `SONG31`..`SONG36` / `OPENSONG` / `WINSONG` / `BOSSSONG` / `MENU` | stream | God of Thunder. 120 Hz in-game, 140 Hz for `menu` |
| HERAD | `.agd`, `.sdb`, `.ha2`, `.hsq`, `.sqz`, `.sqx` | sequence | OPL2 and AdLib Gold songs, including HSQ and SQX compression |
| HSC-Tracker | `.hsc` | tracker | OPL2, 18.2 Hz |
| HSC Packed | `.hsp` | tracker | Packed HSC. Playlist label HSP |
| IMF | `.imf`, `.adlib` | stream | Default 560 Hz. Override with `--rate` or R |
| IMPlay | `.ims` | sequence | AdLib MUS with a timbre name list. Optional BNK banks, Johab titles |
| JBM | `.jbm` | sequence | Johannes Bjerregaard, PIT timing |
| KSM | `.ksm` | sequence | Ken Silverman, 240 Hz. Requires `insts.dat` |
| LAA | `.laa` | sequence | LucasArts iMUSE `ADL ` resources (MI2, Indy 4, DOTT) |
| LDS | `.lds`, `.ld0` | tracker | Loudness Sound System (OPL2) |
| Lucasfilm AD | `.laa` | sequence | Older SCUMM `AD` resources (Indy 3, Monkey Island 1) |
| Master Tracker | `.mtr` | tracker | Versions 1 and 2. The rate comes from the PIT timer |
| MKJamz | `.mkj` | tracker | Up to nine channels with independent timing |
| Mlat Adlib Tracker | `.mad` | tracker | Nine instruments, 32 row patterns, one byte per cell |
| MPU-401 Trakker | `.mtk` | tracker | Packed patterns with HSC playback and 128 order slots |
| Note Sequencer | `.sop` | sequence | Versions 0.1 and 0.2, OPL3 with rhythm, four-operator voices and optional PCM |
| RAC | `.rac` | stream | RAWADATA. AdPlug alias for RAC TSR output |
| RAD | `.rad` | tracker | Reality Adlib Tracker v1.0 and v2.1 |
| RAW | `.raw` | stream | Rdos RAWADATA, including dual OPL2 |
| ROL | `.rol` | sequence | Visual Composer 0.4. Requires a BNK bank |
| SCI0 | `.sci`, `.snd` | sequence | Optional digital PCM. FM needs a patch bank |
| Scream Tracker 3 | `.s3m`, `.as3m` | tracker | Melodic AdLib modules, including those with unpacked PCM samples |
| SNGPlay | `.sng` | stream | `ObsM` at 70 Hz. Faust and Adlib Tracker 1.0 are separate decoders |
| Surprise! Adlib Tracker | `.sa2`, `.sat` | tracker | `SAdT` versions 1 to 9. Title from quoted instrument names. Playlist label SAT for `.sat` |
| Twin TrackPlayer | `.dmo` | tracker | Encrypted TwinTeam modules with S3M effects on nine OPL2 voices |
| Ultima VI | `.m` | stream | Compressed OPL2 command stream at 60 Hz |
| VGM / VGZ | `.vgm`, `.vgz` | stream | OPL-family chips, dual OPL3, Y8950 ADPCM, GD3 metadata |
| WLF | `.wlf` | stream | Default 700 Hz. Override with `--rate` or R |
| MusicV | `.wm`, `.m` | sequence | Six 4-operator OPL3 voices. The `OPL3 DATA` header identifies MusicV |
| Miles XMI | `.xmi` | sequence | AIL sequences. Requires an OPL2 or OPL3 GTL bank |
| XMS-Tracker | `.xms` | tracker | AMUSIC layout under the `MaDoKaN96` signature. Playlist label XMS |
| XSM | `.xsm` | tracker | eXtra Simple Music (`ofTAZ!`) at 5 Hz |

Filename matching ignores ASCII case. For `.m` files, the player checks the
MusicV signature first, then the size and initial LZW code of Ultima VI.
The playlist shows `SNG` for all three formats that use `.sng`. The player
identifies SNGPlay, Faust or Adlib Tracker 1.0 when it reads the song.

KSM requires the `insts.dat` bank. ROL requires a matching BNK bank. SCI0 requires AdLib patches when the resource
uses FM. XMI requires matching program/bank entries in an OPL2 or OPL3 GTL bank.
AdLib MUS uses an SND bank and IMPlay up to three BNK banks when they are
present. Either falls back to a built-in piano and drum kit without them.
The loader searches beside the song, including for remote URLs. Individual
guides list candidate names and errors.

Non-OPL VGMs are not supported. In mixed-chip files, only supported OPL-family
chips and Y8950 ADPCM contribute audio.
SCI1 and later layouts are not SCI0. XMI plays one sequence at a time and does
not emulate a game's complete AIL runtime.

DRO is a millisecond register capture, including output from
[vgz2dro](https://github.com/RealBitdancer/vgz2dro).

Per-format layouts: [formats/](formats/). Adding a format:
[adding-a-format.md](adding-a-format.md). The 1.0.0 goal is in
[Format inventory](retromusic-formats.md).
