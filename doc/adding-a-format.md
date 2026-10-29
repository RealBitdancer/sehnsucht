# Adding a format

sehnsucht format decoders turn file data into timed OPL register writes. Copy
`src/formats/template.zig` for a minimal decoder that compiles.
Formats share the registry and template principles described in
[Plugin architecture](plugins.md).

The playback interface supports OPL2, two OPL3 instances, and optional mixed PCM. Other
chip families still need a playback interface change.

The OPL3 NEW bit (bit 0 of `0x105`) controls how the chip handles writes.
With NEW clear, writes to bank 1 go to bank 0 except for `0x105`. Waveform
writes select waveforms 0 through 3. A C0 write enables both speakers.

Writing to `0x105` reapplies the last operator or channel write in the new
mode. For example, clearing NEW just after a C0 write enables both speakers
on that channel. Both banks keep playing. Clearing NEW leaves the pairing
set by `0x104` intact.

For dual-OPL2 captures, call `chip.enableNew` to access both banks. Use
`chip.withStereoC0` to set both speaker bits (`0x30`) on C0 writes. This
includes the aliases `0xC9` for `0xC7` and `0xCA` for `0xC8`. For native OPL3
captures, preserve the recorded NEW and speaker bits. A channel may be
silent by design.

For a second OPL3 instance, OR `0x200` into the register address passed to
`Chip.writeReg`. Register bit 8 still selects the bank within that chip.
The audio engine routes each write to its own instance. Set `TrackInfo.chip`
and `DumpView.chip` to `dual_opl3` for 36 voices. The second chip starts at
voice index 18. The single-device `chip.fromOpal` adapter accepts only the
first chip's address range. It remains useful for isolated decoder tests.
For registers handled by a source's PCM synthesizer, `Chip.traceReg` records
the write without sending it to Opal. Test sinks can omit this optional hook.

## Files to add or update

Keep each format's parser, playback, and unpacking in its decoder module.
The following modules share code across decoders.

| Module | Role |
|--------|------|
| `src/binary.zig` | VLQ, MIDI parameter, finite float and text helpers |
| `src/formats/hsc.zig` | Shared HSC, HSP and MTK playback and tracker views |
| `src/formats/s3m.zig` | Shared S3M and DMO pattern decoding, playback and tracker views |
| `src/fm.zig` | OPL operator and channel register helpers |
| `src/inflate.zig` | Bounded gzip, zlib, and raw inflate |
| `src/lzw.zig` | LZW decoder for Ultima VI and versions 2 and 6 of A2M and A2T |
| `src/midi_opl.zig` | MIDI-like voice allocation for SCI0 and XMI |
| `src/pcm.zig` | Sample voices for mixed digital PCM |
| `src/protrack.zig` | Protracker-style replay for AMD, SA2, MAD, DFM, MTR, DTM, CFF, FMC, and AdTrack |
| `src/inspector.zig` | Shared I popup used by every visualizer |

1. Copy `src/formats/template.zig` to `src/formats/<name>.zig`.
2. Add the module to `format_modules` in `src/registry.zig`. The registered
   `formats` array is built from that list.
3. Copy `doc/formats/template.md` to `doc/formats/<name>.md`.
4. Add the format to `doc/formats/README.md` and
   [Supported formats](supported-formats.md).
5. If there is a remote list, add it under `playlists/` and to
   [Sample playlists](../playlists/playlists.md).

Registration order is detection order when formats share a path rule. Format
names must be unique. Distinct formats that share an extension stay in
separate modules. `load` returns null when the bytes belong to the other
format. Aliases and wrappers that unpack the same payload stay in the parent
module, as HSP does in `hsc.zig`. The registry checks for unique names
and known visualizer names. `Format.init` copies `visualizer_name` onto the
registered row, so the pane id is declared once.

## Format declaration

Every module exports one `fmt.Format` through `Format.init`, the same pattern
as visualizers and themes. These declarations describe a register-stream
decoder. The module must also implement `load`.

```zig
pub const format_name = "Example";
pub const extensions = &.{".example"};
pub const visualizer_name = "stream";
pub const view_caps = view.ViewCaps.forSource(ExampleSource);

pub const format = fmt.Format.init(@This());
```

`format_name`, `extensions`, `visualizer_name`, `view_caps`, and `load` are required.
`Format.init` copies `visualizer_name` onto the registered `Format`.
`MusicSource.init` stores that same name, and `info()` stamps it onto
`TrackInfo`, so a decoder does not write the pane id a second time. Use
`matchesPath` when an extension is insufficient. `labelForPath`
sets the playlist label when one decoder owns more than one name (`WLF`,
`ADLIB`, `VGZ`, `LD0`, `RAC`, `HSP`). Use the same spelling in
`TrackInfo.format_name`.

`ViewCaps.forSource` checks the public methods on the source type. The
registry checks that those caps satisfy the named visualizer's `requires`.
`TrackInfo.chip` defaults to `opl2`. Set it to `dual_opl2`, `opl3` or
`dual_opl3` as needed. Keep `TrackInfo.system` for display text.
Use `stream` for register dumps, `tracker` for pattern grids, and `sequence`
for MIDI-like or voice-program sources.

## Loading contract

The loader signature is:

```zig
pub fn load(
    gpa: std.mem.Allocator,
    data: []const u8,
    ctx: fmt.LoadContext,
) anyerror!?fmt.MusicSource
```

Return values have distinct meanings:

* Return `null` when the input belongs to another format.
* Return an error when the input is recognized but malformed, unsupported, or
  cannot be loaded.
* Return `error.OutOfMemory` unchanged when allocation fails.
* Return a source when loading succeeds.

The loader lends `data`, `ctx.name`, `ctx.ext` and `ctx.resources` to the
decoder. Copy anything the source needs after `load` returns. The source
owns those allocations and releases them in `deinit`.

Read sequential records with `std.Io.Reader.fixed(data)`. Use `takeByte`,
`takeInt` and `takeStruct` with the file's byte order. Keep offset reads
for tables with independent pointers. Map a short read at the decoder
boundary. `binary.musicError` maps reader failures to `InvalidMusicData`
and passes allocation errors through.

The loader limits each input file to 16 MiB. Check offsets, counts, and
decompressed sizes before allocating. A small compressed input can request
a large output.

When `durationFrames` is absent or returns zero, the player loads a
second source and steps it to the first song boundary. Each load must
produce an independent source.

`track_index` selects an archive member, counting from zero. Clamp it to
the last member. `tick_rate_hz` supplies a requested rate override.
Request banks, dictionaries and other files through
[Named resources and PCM](#named-resources-and-pcm).

If the loaded source still holds every archive member, implement
`selectArchiveTrack` so `,` / `.` retarget that source. The player stops the
device, passes a fresh chip, and re-fetches only when the selection fails.
Clamp `index` the same way as `track_index`. Rebuild any synthesized title,
refresh duration for the new member, and initialize playback on the given chip. Refresh borrowed metadata
and views after selection. Formats that keep only the selected
member (AudioT's one IMF stream) omit the method. Those keys then replay
through the loader. A selection that fails with an error other than
`OutOfMemory` must leave the source unchanged. The player then reloads that
member through the loader, which reports the error like any failed load.

`TrackInfo.title` is metadata, not a display fallback. Leave it `null` when the
file carries no title and the format synthesizes none, so the shell can fall
back to the percent-decoded file name without its extension. A format that
puts the file name there instead defeats that fallback and shows the extension
in the header. Set `title_embedded` only for a title read out of the file.

Published text is UTF-8. Text stored in a DOS file is CP437, so convert
titles, names, and descriptions with `src/cp437.zig` before publishing them.
`decode` fills a caller buffer, `decodeOptional` returns owned text or `null`
for padding alone, and both trim trailing spaces. Allow
`cp437.max_utf8_per_byte` bytes of output per input byte. Text that is already
UTF-8, such as a file name, passes through unchanged.

## Source contract

A source type provides three public methods:

```zig
pub fn step(self: *Source, chip: fmt.Chip) fmt.StepResult
pub fn info(self: *Source) fmt.TrackInfo
pub fn deinit(self: *Source, gpa: std.mem.Allocator) void
```

Create the erased interface with:

```zig
return fmt.MusicSource.init(src, visualizer_name);
```

`MusicSource.init` builds the adapter and vtable. It collects static views
in `views()` and live state in `snapshot()`. The callback takes one
snapshot per output buffer. A missing bank has the value `null`.

For the nine formats that share a replay engine, see
[Protracker-style replay](#protracker-style-replay).

Follow the style the existing decoders share: option structs instead of long
parameter rows, enums for file codes, and layout structs for fixed records.

The adapter discovers these public optional methods by name. The player
consumes `patternView`, `orderView`, `instrumentBank`, `sequenceView`,
`dumpView`, `playhead`, `sequenceState`, `channelState`, and
`selectArchiveTrack`. It also discovers the optional PCM renderer, independent
pattern cursors, and interactive branch handler.

```zig
pub fn patternView(self: *Source) view.PatternView
pub fn orderView(self: *Source) view.OrderView
pub fn instrumentBank(self: *Source) view.InstrumentBank
pub fn sequenceView(self: *Source) view.SequenceView
pub fn dumpView(self: *Source) view.DumpView
pub fn playhead(self: *Source) view.Playhead
pub fn sequenceState(self: *Source) view.SequenceStateBank
pub fn channelState(self: *Source) view.ChannelStateBank
pub fn patternCursors(self: *Source) view.PatternCursorBank
pub fn renderPcm(self: *Source, stereo: []i32) void
pub fn branch(self: *Source, label: u16, chip: fmt.Chip) bool
pub fn getTickRate(self: *Source) u32
pub fn setTickRate(self: *Source, hz: u32) void
pub fn durationFrames(self: *Source) u64
pub fn selectArchiveTrack(self: *Source, gpa: std.mem.Allocator, index: u32, chip: fmt.Chip) anyerror!void
```

`instrumentBank` may also supply `macroStep` for visible macro-table windows.
View callbacks read immutable source data. Their backing storage and borrowed
strings remain valid while that archive member is selected, until the source
is retargeted or deinitialized. Returned values are copies, and callbacks
that fill a destination use the caller's scratch buffer. After load, `step`
may write only playback scalars and voice working state.

`step` applies register writes until it reaches a delay or an end condition.
`frames` is the number of output frames before the next step. Set `done` at a
song boundary. On the next call, a looping source continues from its repeat
position with the state that the format retains. A loop need not return to
the start of the file. Frames returned with `done` still belong to the final
audible interval. Rendering and seeking count the boundary after those
frames. A zero-frame boundary takes effect immediately.

Seeking needs no decoder support. The player rebuilds the source from the same
bytes at the current tick rate, then runs `step` and `renderPcm` up to the
target without rendering the chips. `step` must therefore produce the same
writes whether or not audio was rendered in between.

Set `TrackInfo.loop` explicitly when single-file playback should repeat. It
defaults to false, which parks playback at the first song boundary. This flag
describes source behavior, including whole-file repeats without a stored loop
point. Playlist loop is a separate player setting.

Keep each call bounded, including command runs that produce no delay. Playback
and PCM rendering must not allocate or perform file or network I/O.

Metadata and static views borrow source-owned storage. Metadata strings cannot
point into the load input unless it was copied. Live playheads and channel
snapshots contain values rather than pointers and pass to the UI through the
bridge. A view callback must not read state being mutated by the audio thread.

`deinit` runs exactly once for every returned source, including duration probes
and failed higher-level loads.

## Visualizers

Declare `pub const visualizer_name` and `pub const view_caps` on the format
module. `Format.init` copies both onto the registered `Format`. Pass
`visualizer_name` into `MusicSource.init`. Do not set `TrackInfo.visualizer`
in `info()`. `MusicSource.info` stamps the pane id.

| Plugin | `requires` | Optional | Source methods |
|--------|------------|----------|----------------|
| `tracker` | `pattern` | `order`, `instruments` | `patternView`, plus `orderView` / `instrumentBank` when claimed |
| `sequence` | `sequence` | `instruments` | `sequenceView` |
| `stream` | none | `dump`, `instruments` | `dumpView` when the file has dump metadata |

Pattern grids such as HSC, MTK and S3M use `tracker`. BMF uses the same
view with a separate cursor for each channel. MIDI-like and bytecode
sequencers such as MUS, SOP, HERAD and D00 use `sequence`.
See the [visualizer mapping](visualizer-architecture.md#current-mapping)
for the full list.
Register dumps use `stream`.

Construct a view with `.init(self, .{ ... })`. Supply its data fields.
The adapter binds public methods and supplies the context pointer.
In `src/view.zig`, fields before `ctx` form the initializer's options.
The fields after `ctx` hold the callbacks.

| View | Required method | Optional methods |
|------|-----------------|------------------|
| `PatternView` | `cellAt` | `channelInfo`, `effectLexicon`, `patternName`, `riffName` |
| `OrderView` | `orderEntry` | `channelRef` |
| `InstrumentBank` | `instrumentAt` | `macroStep` |
| `SequenceView` | `trackAt` | `eventAt`, `eventsInRange`, `eventLexicon`, `programAt`, `bytecodeWindow`, `bytecodePage`, `labelTable`, `branchAt`, `markerAt` |

For timed events, supply `event_count` and `eventAt`. The shared
`SequenceView.readTicks` finds both ends of the requested interval by
binary search. A decoder with its own index can supply `eventsInRange`.

`SequenceView.position_unit` defaults to `tick`. Set it to `event_index`
when `Playhead.tick` identifies a command by index, as in BAM. Timed command
lists must supply `eventAt` in stable tick order so the visualizer can find
the current passage without scanning the whole song on each frame.

The registry checks the required views at compile time. At load time
`assembleTrack` also checks `viz.requires.subsetOf(src.views().caps())`.
A mismatch returns `error.MissingVisualizerData`.
`playhead` publishes the live cursor. Stream dump formats can omit every view
and still draw, because the PCM analyzer and meters come from `Bridge`.

The tracker pane is the complete module viewer. Window size may change
geometry (scroll, page, compact padding). It must not hide a provided region.
If the source exposes a field, that field stays on screen or one key away
(`CH a-b of n`, `ORDER i/len`, `Ixxx/n`, `MACRO a/b`). Below height 20 the
tracker keeps compact region strips with the grid below. Sequence scales
its mixer and spectrum down before using a single strip at the smallest
sizes. Stream pairs an OPL voice rack with its analyzer, then falls back to
a note strip or the analyzer alone when space is short. The inspector keeps
the full source details available in each layout.

## Protracker-style replay

Use `protrack.Source(Song, layout)` for formats with the same row and
tick rules as AMD and SA2. The layout sets instrument counts, text
limits, columns and the optional effect lexicon. See
[Mlat](https://github.com/RealBitdancer/sehnsucht/blob/v0.4.0/src/formats/mad.zig)
for a small example.

The decoder provides a `Song` with the following fields and methods.

* A `tracks` field holding `protrack.Tracks`. The source owns the tracks
  after `Source.create` succeeds.
* An optional `pub const config: protrack.Config`. It sets the row count, the
  F-number table, the volume model (`.standard` or Faust's averaged levels),
  whether a new note clears `0xB0` first, and whether channels start on
  instruments 0 to 8 with those instruments' volumes.
* `cell(pattern, voice, row) ?protrack.Cell`, which decodes one stored cell
  into a note, an instrument, and a `protrack.Effect`. `null` means the channel
  has no track in that pattern and reads nothing.
* `instrument(index) protrack.Instrument`, which must answer for every index a
  cell can name.
* An optional `arpeggioTable() ?*const protrack.ArpeggioTable`, found by name,
  for SA2's instrument arpeggios.

The `.hertz` and `.bpm` clocks follow tempo commands. The `.fixed` clock
keeps its starting rate. A rate of 0 Hz selects 18.2 Hz. The BPM clock
requires a positive starting tempo and ignores later changes to zero.

`protrack.Tracks` maps patterns to tracks. `protrack.Order` follows jumps
within the declared list of up to 256 entries. `Player.init` returns `null`
if the starting tempo is invalid or no pattern is reachable from position 0.
A jump outside the list during playback ends the pass and returns to the
first playable order. A stored note of 127 releases the voice. Arpeggio
calculations clamp the pitch to notes 1 through 96.

The source supplies the player, metadata, tracker views and live state.
During loading, it follows the same row commands as playback to measure
duration. The calculation includes tempo changes, jumps and delays. It
skips note synthesis and stops after at most one pattern per order slot.
If the traversal finds no boundary, the loader can still measure by
stepping an independent source.

For register tests, `fmt.TestChip` records the last byte written to each
register and counts writes. Use `recorder.chip()` to pass it to a decoder.
A test that needs the order of writes can supply its own sink.

## Errors

Declare the message for a malformed file in the decoder module. AMUSIC
uses the following declaration.

```zig
pub const invalid_file = fmt.invalidFile(error.InvalidAmd, "AMUSIC");
```

The registry supplies `invalid AMUSIC file` to `loadErrorLabel`. Keep
specific messages for a missing instrument bank or bad checksum in
`src/loaderr.zig`.

Do not discard allocation errors from optional metadata. Validate malformed
optional sections without failing the track, but propagate `error.OutOfMemory`.

## Named resources and PCM

New decoders should export
`resourceRequests(gpa, path, data) ![]fmt.ResourceRequest` for companion files.
It runs on the fetch worker after reading the primary file. Decline unrelated
bytes with an empty owned slice, even when the filename extension matches.
`ResourceRequest.init` owns the name and candidate paths. The worker tries
them in order and limits combined resource bytes to 64 MiB. Cancellation
and allocation failures always stop the load.

| `on_failure` | When every candidate fails |
|--------------|----------------------------|
| `missing_resource` (default) | Return `MissingResource` |
| `propagate` | Return the last read error |
| `ignore` | Leave the optional resource out |

`ctx.resource("name")` returns the selected bytes. `ctx.findResource("name")`
also gives the zero-based candidate number. AudioT uses that number to
distinguish raw and compressed data. The player keeps it with the bytes
for seeking.

A source may provide `renderPcm(self, stereo: []i32) void`. The engine clears
this interleaved stereo buffer before calling it. Samples use signed 16-bit
amplitude with 32-bit mixing headroom. Render exactly the requested frames at
`ctx.sample_rate`, without allocation, I/O, or changing the OPL registers.
`step` controls note changes and timing. The engine never renders beyond its
current wait. It sums PCM and OPL output, measures levels before volume
and mute, then applies gain and clips the output to 16 bits. Pause stops
both renderers.
`src/pcm.zig` supplies mono/stereo sample voices with interpolation and loops.
S3M uses them for pitched samples and SOP for one-shot samples.
`src/y8950.zig` supplies the Y8950 Delta-T sample decoder.

An optional `pcmState(self) view.PcmState` publishes two sample-voice slots.
Each slot reports presence, playback and repeat state, memory or CPU mode,
speaker mute, byte addresses, effective rate, volume, and level. The engine
copies this pointer-free state to `Bridge.pcm` on the audio thread. Set
`DumpView.adpcm_voices` for the Y8950 rows in Stream. The snapshot clears with
the other live state when loading a song.

A PCM source must provide a duration when its end depends on sample rendering.
The duration probe only calls `step`. SCI0 provides its own duration.

## Live views and interactive branches

`patternCursors` returns a pointer-free `PatternCursorBank`, one optional
order, pattern, and row per logical channel. The tracker follows each active
cursor in a per-channel stream. BMF uses this to repeat a section on one
channel while the others advance. Shared trackers can omit it.
`SequenceStateBank.voices` lists simultaneous notes and their actual OPL voice
or PCM role. The older channel slots still carry channel controls and cursors.

Sequence sources should expose `eventAt` for complete event inspection.
Voice programs can supply `bytecodePage(ctx, channel, from, skip, dest)` to
page from a stable bytecode offset without truncating at the UI's scratch
buffer. Its count describes the entire window before `skip`.
BAM and ADL use structured branch payloads for jumps, calls, returns, and loops.
BAM targets are labels with repeat counts, and ADL targets are sound-data offsets.
A note-off with note 255 means release the voice without naming a pitch.

`SequenceView.branchAt` and `branch_count` describe explicit interactive
branch targets. A source's optional `branch(label, chip) bool` executes on the
audio thread. The inspector sends a label through `Bridge.branch_request`.
A successful branch discards the outstanding wait. The source decides which
notes and loop state must be cleared. A rejected label leaves playback intact.
