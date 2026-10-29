# RAW / RAC (Rdos / RAC raw OPL capture)

**Extensions:** `.raw`, `.rac` (case-insensitive)
**Chip:** OPL2 (optional second chip via bank select)
**Module:** `src/formats/raw.zig`

A register capture produced by RdosPlay and related tools (historically RAC).
Each record is a register write or a control code. Timing comes from the PC
interval timer divisor stored in the file. `.rac` is the same layout. AdPlug
registered that alias for CrawPlayer. The original RAC TSR wrote `RACDATA.RAW`.

External reference:
[AdPlug RAW player](https://github.com/adplug/adplug/blob/master/src/raw.cpp).

## Identification

1. The path ends in `.raw` or `.rac`, ignoring case.
2. The first eight bytes are exactly `RAWADATA`.
3. At least ten header bytes and one complete two-byte record are present.

A `.rac` path reports format name `RAC`. A `.raw` path reports `RAW`.

A bad magic value means the input is not RAWADATA (return `null`). Truncated
bodies after a valid magic return `error.InvalidRaw`.

## File layout

All multi-byte integers are little-endian.

| Offset | Size | Field |
|-------:|-----:|-------|
| 0x00 | 8 | ASCII `RAWADATA` |
| 0x08 | 2 | Initial timer divisor (`speed`) |
| 0x0A | … | Record stream |

A zero divisor is treated as `0xFFFF` (about 18.2 Hz).

### Records

Each record is two bytes:

| Byte | Field |
|-----:|-------|
| 0 | `param` (data / delay / control argument) |
| 1 | `command` (OPL register or control code) |

### Control codes

| `command` | `param` | Meaning |
|----------:|--------:|---------|
| `0x00` | *N* | Delay *N* ticks (*N* = 0 means 256) |
| `0x02` | `0` | Next record is the new speed: `param + (command << 8)` |
| `0x02` | `1`, `2` | Select chip *C* − 1 (bank `0x100 * (C - 1)`) |
| `0x02` | other | Ignored. The active bank stays selected, as in AdPlug |
| `0xFF` | `0xFF` | End of stream |
| other | *V* | Write register `command` with value `param` on the active bank |

A stored delay of zero is interpreted as 256 ticks.
AdPlug uses an 8-bit delay counter. A stored zero underflows to 255, and
together with the update that consumed the record that is also 256 ticks.

### Optional tags

After the `FF FF` end marker, some files store:

| Marker | Content |
|--------|---------|
| `0x1A` | NUL-terminated title (up to 40 bytes) |
| `0x1B` | NUL-terminated author (up to 60 bytes) |
| `0x1C` | Description (ignored for playback) |

Older archives omit `0x1B` and place a printable author string directly after
the title. Tag bytes are never played.

## Decoding

1. Read the header and isolate the stream up to and including the first `FF FF`
   end marker. The record after a set-speed command is a 16-bit operand rather
   than a command, so a speed of `0xFFFF` is skipped instead of ending the
   stream.
2. On load, write OPL register `0x01` = `0x20` (waveforms enabled).
3. For each record, apply the control table above.
4. Register writes use bank base `0` or `0x100` for the second chip.

`step` batches register writes and control ops until the next delay (or end).
A single call caps work at 4096 ops and returns `frames = 0` if it hits that
limit without a delay, so a hostile stream of writes with the delay only at the
end cannot stall the audio thread or the duration probe. The next `step`
continues from the same cursor.

## Timing

Refresh rate in hertz is:

```text
rate = 1_193_180 / speed
```

where `speed` is the current divisor (header value, then any mid-stream update).
A delay of *N* ticks becomes:

```text
frames = rescale(N * speed, 1_193_180, sample_rate)
```

with the shared fractional carry used by other stream formats.

## Playback

RAW and RAC use the stream visualizer. The decoder enables NEW at load time
so a second OPL2 can use bank 1 (`0x100`). It sets both speaker bits
(`0x30`) on writes to `C0` through `C8` and the aliases `C9` and `CA`.

When the stream ends, the decoder resets the cursor, bank, and timer divisor
to their initial values and reports a song boundary (`done`). Each pass starts
at the header clock. The dump view also reports that initial divisor, so its
metadata does not change during playback.

## Metadata

A tag title is embedded metadata when non-empty. Author maps to the track
artist field. Files without tags report no title so the shell can fall back to
the file name.

## Errors

Paths without `.raw` or `.rac` are not claimed. Wrong magic declines the file. A
valid magic with a truncated header or a body shorter than one record returns
`error.InvalidRaw`.
