# Format documentation

These documents describe the binary layouts and playback rules for each
decoder.
The user-facing list is
[Supported formats](../supported-formats.md).

See [Adding a format](../adding-a-format.md) for the decoder interface,
ownership rules, and registration steps. Start a decoder by
copying `src/formats/template.zig`. Visualizer mapping and view contracts are
in [Visualizer architecture](../visualizer-architecture.md).

Copy [template.md](template.md) when documenting a new format. Keep its primary
sections in order. Add format-specific subsections where the binary layout or
decoder state requires them. Playback sections name the visualizer, the views
the source publishes, and what remains available only through Inspect.

| Format | Extensions / paths | Visualizer | Doc |
|--------|--------------------|------------|-----|
| AdLib MUS / IMPlay | `.mus`, `.mdy`, `.ims` | sequence | [mus.md](mus.md) |
| AdLib Tracker II | `.a2m`, `.a2t` | tracker | [a2m.md](a2m.md) |
| ADL | `.adl` | sequence | [adl.md](adl.md) |
| Adlib Tracker 1.0 | `.sng` | tracker | [adtrack.md](adtrack.md) |
| AMUSIC / XMS-Tracker | `.amd`, `.xms` | tracker | [amd.md](amd.md) |
| AudioT | `AUDIOT.*` / `AUDIO.*` / `AUDIOHED.*` | stream | [audiot.md](audiot.md) |
| BAM | `.bam` | sequence | [bam.md](bam.md) |
| Beni Tracker | `.pis` | tracker | [pis.md](pis.md) |
| BoomTracker | `.cff` | tracker | [cff.md](cff.md) |
| CMF | `.cmf` | sequence | [cmf.md](cmf.md) |
| DeFy Adlib Tracker | `.dtm` | tracker | [dtm.md](dtm.md) |
| Digital-FM | `.dfm` | tracker | [dfm.md](dfm.md) |
| DRO | `.dro` | stream | [dro.md](dro.md) |
| Easy AdLib | `.bmf`, `.xad` | tracker | [bmf.md](bmf.md) |
| EdLib D00 | `.d00` | sequence | [d00.md](d00.md) |
| Faust Music Creator | `.sng` | tracker | [fmc.md](fmc.md) |
| FM-Kingtracker | `.fmk` | tracker | [fmk.md](fmk.md) |
| GOT | `.got`, `SONG1`..`SONG4` / `SONG21`..`SONG25` / `SONG31`..`SONG36` / `OPENSONG` / `WINSONG` / `BOSSSONG` / `MENU` | stream | [got.md](got.md) |
| HERAD | `.agd`, `.sdb`, `.ha2`, `.hsq`, `.sqz`, `.sqx` | sequence | [herad.md](herad.md) |
| HSC / HSP | `.hsc`, `.hsp` | tracker | [hsc.md](hsc.md) |
| IMF / WLF | `.imf`, `.wlf`, `.adlib` | stream | [imf.md](imf.md) |
| JBM | `.jbm` | sequence | [jbm.md](jbm.md) |
| KSM | `.ksm` | sequence | [ksm.md](ksm.md) |
| LAA | `.laa` (iMUSE `ADL `) | sequence | [laa.md](laa.md) |
| LDS | `.lds`, `.ld0` | tracker | [lds.md](lds.md) |
| Lucasfilm AD | `.laa` (`AD` resource) | sequence | [lucasfilm.md](lucasfilm.md) |
| Master Tracker | `.mtr` | tracker | [mtr.md](mtr.md) |
| MKJamz | `.mkj` | tracker | [mkj.md](mkj.md) |
| Mlat Adlib Tracker | `.mad` | tracker | [mad.md](mad.md) |
| MPU-401 Trakker | `.mtk` | tracker | [mtk.md](mtk.md) |
| Note Sequencer | `.sop` | sequence | [sop.md](sop.md) |
| RAD | `.rad` | tracker | [rad.md](rad.md) |
| RAW / RAC | `.raw`, `.rac` | stream | [raw.md](raw.md) |
| ROL | `.rol` | sequence | [rol.md](rol.md) |
| Surprise! Adlib Tracker | `.sa2`, `.sat` | tracker | [sa2.md](sa2.md) |
| SCI0 | `.sci`, `.snd` | sequence | [sci.md](sci.md) |
| Scream Tracker 3 | `.s3m`, `.as3m` | tracker | [s3m.md](s3m.md) |
| SNGPlay | `.sng` | stream | [sng.md](sng.md) |
| Twin TrackPlayer | `.dmo` | tracker | [dmo.md](dmo.md) |
| Ultima VI | `.m` | stream | [u6m.md](u6m.md) |
| VGM / VGZ | `.vgm`, `.vgz` | stream | [vgm.md](vgm.md) |
| MusicV | `.wm`, `.m` | sequence | [wm.md](wm.md) |
| Miles XMI | `.xmi` | sequence | [xmi.md](xmi.md) |
| XSM | `.xsm` | tracker | [xsm.md](xsm.md) |

## Shared modules

Keep each format's parser, playback, and unpacking in its decoder module.
These modules serve more than one decoder.

| Module | Role |
|--------|------|
| `src/binary.zig` | VLQ, MIDI parameter, finite float and text helpers |
| `src/formats/hsc.zig` | Shared HSC, HSP and MTK playback and tracker views |
| `src/formats/s3m.zig` | Shared S3M and DMO pattern decoding, playback and tracker views |
| `src/fm.zig` | OPL operator and channel register helpers |
| `src/inflate.zig` | Bounded gzip, zlib, and raw inflate (VGZ, zip members) |
| `src/lzw.zig` | LZW decoder for Ultima VI and versions 2 and 6 of A2M and A2T |
| `src/midi_opl.zig` | MIDI-like voice allocation for SCI0 and XMI |
| `src/pcm.zig` | Sample voices for mixed digital PCM |
| `src/protrack.zig` | Protracker-style replay for AMD, SA2, MAD, DFM, MTR, DTM, CFF, FMC, and AdTrack |
| `src/inspector.zig` | Shared I popup used by every visualizer |

`labelForPath` sets the playlist label when one decoder handles several
names, such as `A2M` and `A2T` or `MUS` and `IMS`. Use the same spelling in
`TrackInfo.format_name`. The playlist labels `.m` and `.sng` files as `M` and
`SNG`. Track information shows the format detected from the file contents.

Decoder modules live under `src/formats/`. Registration order is in
`src/registry.zig`. That order is detection order when formats share a path
rule.

OPL2/OPL3 formats are listed in [Format inventory](../retromusic-formats.md).
The 1.0.0 goal is current AdPlug coverage at a minimum, plus lesser-known DOS
game formats.
