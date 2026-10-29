# Sample playlists

The lists contain URLs.
Remote tracks download into memory from
[Modland](https://modland.com/), the [OPL Archive](https://opl.wafflenet.com/),
the [Internet Archive](https://archive.org/),
[DiscMaster](https://discmaster.textfiles.com/), AdPlug's GitHub repository
and site, an ftp.mpoli.fi mirror, and an AIL archive on GitHub.
They need network access.

From the extracted release folder, run `./sehnsucht playlists/bitdance.m3u`
on Linux or macOS, or `.\sehnsucht.exe playlists\bitdance.m3u` in PowerShell.
From the source tree, run `zig build run -- playlists/bitdance.m3u`.

| Path | What |
|------|------|
| `playlists/bitdance.m3u` | 44 tracks, one per format, each tagged with a fitting theme |
| `playlists/hsc.m3u` | 234 HSC modules (mostly Hannes Seifert) |
| `playlists/hsp.m3u` | 2 HSC Packed files |
| `playlists/rad.m3u` | 127 RAD modules |
| `playlists/a2m.m3u` | 277 AdLib Tracker II modules from Modland |
| `playlists/lds.m3u` | 185 tracks (184 Modland `.lds` plus AdPlug `GENORI.LD0`) |
| `playlists/vgm.m3u` | 1341 OPL-family VGZ dumps |
| `playlists/dro.m3u` | 2 DRO captures |
| `playlists/raw.m3u` | 316 RAW captures |
| `playlists/rac.m3u` | 34 original RAC / RdosPlay sample captures (DiscMaster Audio Toolkit CD) |
| `playlists/bam.m3u` | 29 BAM tracks |
| `playlists/xsm.m3u` | 4 XSM demos from FMLIB |
| `playlists/xmi.m3u` | Original AIL demo archive with three sequences and its remote `SAMPLE.AD` bank |
| `playlists/cmf.m3u` | 443 CMF songs |
| `playlists/imf.m3u` | 240 IMF and ADLIB tracks |
| `playlists/wlf.m3u` | 27 Wolfenstein 3D WLF rips (`jpb1991`) |
| `playlists/audiot.m3u` | 3 Muse archives (Wolf3D, Blake Stone shareware, Spear of Destiny demo) |
| `playlists/adl.m3u` | 43 Westwood ADL files (Dune II, Kyrandia 1, Eye of the Beholder I/II) |
| `playlists/got.m3u` | 7 GOT tracks (shareware episode 1 from GOTRES.DAT) |
| `playlists/sng.m3u` | 2 SNGPlay streams shipped with SNG Player v1.0 |
| `playlists/jbm.m3u` | 9 Johannes Bjerregaard tracks |
| `playlists/ksm.m3u` | 41 Ken Silverman songs (Ken's Labyrinth and others). Each folder's `insts.dat` loads beside the song |
| `playlists/laa.m3u` | 284 LucasArts AdLib songs (Indy 3 and 4, Monkey Island 1 and 2, Day of the Tentacle) |
| `playlists/d00.m3u` | 122 EdLib D00 modules (Drax, JCH, Laxity, Metal and others). Multi-song files select subsongs with `,` / `.` |
| `playlists/wm.m3u` | 21 MusicV songs (root `.wm` files in AdPlug [MusicV.zip](https://adplug.github.io/library/files/MusicV.zip)). The player unpacks the zip when the host does not |
| `playlists/mus.m3u` | 55 AdLib MUS songs from DiscMaster (Kung Fu Louie and the `adlibm.zip` library). Each loads the SND bank of the same name |
| `playlists/ims.m3u` | 11 IMPlay songs from AdPlug [IMPlay.zip](https://adplug.github.io/library/files/IMPlay.zip), with `STANDARD.BNK` from the same folder |
| `playlists/amd.m3u` | 143 AMUSIC modules from Modland |
| `playlists/xms.m3u` | 6 XMS-Tracker modules from Modland |
| `playlists/sa2.m3u` | 75 Surprise! Adlib Tracker 2 modules from Modland |
| `playlists/sat.m3u` | 27 Surprise! Adlib Tracker modules from Modland. The one stored as `praises.dat` is left out |
| `playlists/mad.m3u` | 26 Mlat Adlib Tracker modules from Modland |
| `playlists/dfm.m3u` | 21 Digital-FM modules from Modland |
| `playlists/mtr.m3u` | 19 Master Tracker modules from Modland |
| `playlists/dtm.m3u` | 3 DeFy Adlib Tracker modules from Modland |
| `playlists/cff.m3u` | 6 BoomTracker modules from Modland |
| `playlists/fmc.m3u` | 7 Faust Music Creator modules from Modland |
| `playlists/adtrack.m3u` | 1 Adlib Tracker 1.0 song from Modland. `song1.ins` loads beside it |
| `playlists/mtk.m3u` | 2 MPU-401 Trakker songs from Modland |
| `playlists/bmf.m3u` | 24 Easy AdLib songs from AdPlug's [FMPlay archive](https://adplug.github.io/library/files/FMPlay.zip) and 3 XAD files from Modland |
| `playlists/sop.m3u` | 19 Note Sequencer songs from [Note10b2.zip](https://adplug.github.io/library/files/Note10b2.zip) and 2 from AdPlug's test collection |
| `playlists/s3m.m3u` | 42 Scream Tracker 3 modules from Modland and AdPlug, including songs with both FM and PCM |
| `playlists/herad.m3u` | 32 HERAD songs from Modland and AdPlug, in plain and compressed form |
| `playlists/fmk.m3u` | 7 FM-Kingtracker modules by Sami Wilenius and Kulor from Modland |
| `playlists/dmo.m3u` | 26 Twin TrackPlayer modules by Benjamin Gerardin from Modland |
| `playlists/pis.m3u` | 28 Beni Tracker modules by The Hardliner from Modland |
| `playlists/u6m.m3u` | 12 Ultima VI songs from Modland |
| `playlists/mkj.m3u` | 17 MKJamz songs from Modland |

Keen AudioT on Archive.org is only the compressed `AUDIO.CK4` lump. The header
and Huffman dictionary stay inside the EXE, so that set is not playable
remotely.

How playlists work in the player is in the
[README](../README.md#playlists) and in
[Hotkeys and playlist modes](../doc/hotkeys-and-playlist-modes.md).

The XMI list points to the original AIL demo preserved in
[XMI2MID's reference archive](https://github.com/mattseabrook/XMI2MID/tree/main/Reference/AIL2).
Its three sequences are "Couple Days Off", "Row, Row, Row Your Boat", and
"An Die Freude". Use comma and period to select a sequence. The player fetches
`SAMPLE.AD` beside `DEMO.XMI`. The PC-speaker demo is not included.
