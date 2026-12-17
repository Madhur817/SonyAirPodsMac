# Supporting more brands

OpenSoundLink started with Sony's MDR protocol. This document covers what public sources say about other brands' protocols, a brand-neutral design that gives every brand the same native, AirPods-style experience, and the plan for getting there.

**Status (phase 2):** Sony runs behind the brand-neutral `HeadsetDriver` like every other brand (`OpenSoundLink/Brands/Sony/`), and the app starts the OPPO / OnePlus / realme driver (`Brands/OPPO/`), the Nothing / CMF driver (`Brands/Nothing/`), the Anker Soundcore driver (`Brands/Soundcore/`), the Bose driver (`Brands/Bose/`), the Samsung Galaxy Buds driver (`Brands/Samsung/`), the Xiaomi / Redmi driver (`Brands/Xiaomi/`) and the Huawei / Honor driver (`Brands/Huawei/`) for headphones the detector names. `swift test` runs all of them as the `HeadsetCore` target. The OPPO, Nothing, Soundcore, Bose, Samsung, Xiaomi and Huawei drivers haven't been tried on real headphones yet (see [What needs real earbuds](#what-needs-real-earbuds)); [section 4](#4-phase-2-moving-sony-behind-the-abstraction) says how phase 2 was done and where it departs from the plan.

| Phase | What | State |
|---|---|---|
| 1 | Research, this design, the OPPO / OnePlus / realme core with tests | done |
| 1b | The Nothing / CMF core with tests ([section 1b](#1b-research-nothing-and-cmf)) | done |
| 1c | The Soundcore core with tests ([section 1c](#1c-research-anker-soundcore)) | done |
| 1d | The Samsung Galaxy Buds driver with tests, wired in ([section 1d](#1d-research-samsung-galaxy-buds)) | done |
| 1e | The Bose core with tests, wired into the app ([section 1e](#1e-research-bose)) | done |
| 1f | The Xiaomi / Redmi driver with tests, wired in ([section 1f](#1f-research-xiaomi-and-redmi)) | done |
| 1g | The Huawei / Honor driver with tests, wired in ([section 1g](#1g-research-huawei-and-honor)) | done |
| 2 | Move Sony behind `HeadsetDriver`, make the UI brand-neutral, wire in the OPPO, Nothing and Soundcore drivers | done |
| 3+ | More brands, one driver each (order in [Brand order](#brand-order)) | later |

---

## 1. Research: OPPO, OnePlus and realme

OnePlus, OPPO and realme earbuds share one protocol. OnePlus and OPPO use it through HeyMelody, and realme through realme Link. DIZO (a realme sub-brand) uses it too.

### Sources

| Source | Licence | What it gives |
|---|---|---|
| [QuickBuds](https://github.com/spizganed/QuickBuds) `docs/OPPO-PROTOCOL.md`, model list `app/src/main/assets/models.json` (checked 2026-12-15) | GPL-3.0 | The full wire format, tagged by evidence: frames captured on the author's OnePlus Buds 4, user report logs, firmware images, and the vendor apps' behaviour. About 140 models |
| [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge) `service/devices/oppo/` (GitHub mirror, snapshot of 2024-12-22; Codeberg was not reachable from the research machine) | AGPL-3.0 | An independent implementation of the framing, battery, firmware, touch controls and find-my-buds. It confirms the service UUID and the header. Its 2026.11 release adds ANC levels, which wasn't readable here |
| nordbuds, OpoMelodyTray, OP-Buds-4-PC-Controls, encobuds (GitHub; MIT or Apache-2.0) | various | Small tools for one model each. They agree on the transport. Not used for bytes |

No code was copied. The bytes are facts, re-implemented in our own Swift and checked against the captured frames that QuickBuds quotes. Each layout has a unit test.

### Transport

- **Bluetooth Classic RFCOMM**, not BLE: one long-lived channel, and the buds push events at any time. On macOS this works with IOBluetooth, exactly like the Sony channel.
- SDP service UUIDs, tried in this order:
  1. `0000079A-D102-11E1-9B23-00025B00A5A5` (the one that carries the protocol on OnePlus Buds 4, Buds Pro 3 and Nord Buds 4 Pro, per their firmware).
  2. `00001107-D102-11E1-9B23-00025B00A5A5`.
  3. Plain SPP `00001101-…`, only when the buds list neither of the first two (many realme models).

  A stale SDP cache can open SPP on OnePlus buds as a silent link, so the session reports a link that stays silent for 8 s (`onSilentLink`) and the adapter tries the next service.
- Closing the case lid ends the channel. That's normal, not an error.
- Brand detection works from the vendor UUIDs above, then the BLE manufacturer-data company IDs `0x079A` (OPPO) and `0x072F` (OnePlus), then the name. Plain SPP is never evidence, because too many devices list it.

### Framing

```
AA <TotalLen> <Slice> 00 [<Fsn>] <Cmd u16 LE> <Seq> <PayLen u16 LE> <Payload>
```

- TotalLen is LEB128 (one byte below 128) and counts every byte after itself. There is no checksum and no byte escaping.
- Slice: `00` whole message, `01` / `02` / `03` first / middle / last slice. Fsn is present only in a slice. Higher bits (`08`, `04`) flag an unsolicited message and don't change the layout.
- A reply sets bit 15 of the command (`0x0106` → `0x8106`) and repeats our Seq. Pushes use Seq `FF`. The realme Buds T100/T110 answer with their own Seq, so the session matches replies on the command and keeps one request in flight.
- Command classes: `01xx` query, `02xx` events and pushes (`0x0204`), `04xx` write (reply `84xx` with a status byte; `00` means accepted, not applied, so read the value back), `05xx` requests from the buds.

### Commands the core uses

| Function | Request | Reply / push |
|---|---|---|
| Command bitmap | `0100` | `8100 00 <bits LSB first>`: bit *n* enables a fixed command list; the core sends nothing the bitmap disables |
| Model | `0103` | `8103 00 <id 3 bytes LE>`, e.g. `00 14 54 06` = `065414` (OnePlus Buds 4) |
| Offered events | `0200` | `8200 00 <count> <codes>` |
| Subscribe | `0205 <count> <codes>`, or `0201 <code>` each without bitmap bit 22 | Code `03` is required, or ANC changes made on the buds are silent |
| Battery | `0106` | `8106 00 <count> (<part> <raw>)…`; push `0204 01 …`. Part 1 left, 2 right, 3 case; level `raw & 7F`, charging `raw & 80`; 0 = unknown |
| Wearing | `0109` | `8109 [00] <count> (<part> <state>)…`; push `02`. State bit 1 = in ear |
| Noise control get | `010C 01 01` | `810C 00 01 01 <mask LE>`; push `0204 03 01 01 <mask>` |
| Noise control set | `0404 01 01 <mask LE>` (one bit, fewest bytes) | `8404 <status>`; `0E` = no bud in an ear |
| EQ preset get / set | `010F` / `0406 <id>` | `810F 00 <id>`; the buds send `0504 <id>` on a change. An id outside the model's table is logged; a model with no table but bitmap bit 10 gets one read, only for that log |
| Gesture table get / set | `0108` / `0401 <count> (<dev> <button> <act> <fn>)…` | `8108 00 <count> <entries>`; `8401 <status>` (`00` accepted, not proof: the table is read back 600 ms later). Bitmap bit 3 gates both |
| Feature switches get / set | `010D <count> <ids>` / `0403 <id> <01\|00>` | `810D 00 <count> (<id> <value>)…` lists only the ids the buds have; `8403 <status>` (`01` no such id, `02` refused now); changes arrive as `0503 <count> (<id> <value>)…` or, for game mode, push `05 <state>`. Bitmap bit 7 gates `0403` |
| Firmware | `0105` | `8105 00 <count> "1,2,138,2,2,138,…"` → `138.138.105` |
| Buds' requests | `0500` time, `050C`, `051C`, `051D`, push `F2` | Answered as documented. Without the time answer, the Nord Buds 3 Pro reset the link 3–5 s after connecting |

Init order, following the vendor app: wait 300 ms, then bitmap → model → offered events → subscribe → queued user changes → noise mode, battery, wearing, firmware, EQ, `010D 02 05 06` (or `28`) on models with low latency, and `0108` on models with touch controls. After that the buds push battery, wearing and noise changes, and the session re-reads the battery every 5 minutes because some models don't push the case.

### Model differences (the hard part)

The buds don't describe their noise-control modes, and **the bits differ per model**. The Buds 4's Off bytes turn ANC *on* on another family. On some models the SET bit and the reported bit differ as well (Buds 4: set Off with bit 0, but the buds report `0x0008`; Transparency is set with bit 2 and reported as `0x0100`). So noise control and EQ come from a model table (`OPPOModelCatalog`), keyed by exact Bluetooth name first, then product ID, as the vendor apps do. A model missing from the table still gets battery, wearing and firmware, but no noise or EQ controls: we never guess bits.

The table holds 41 entries (40 models; the realme Buds T100 has two product ids). Their noise-control layouts:

| Layout | Models | Evidence |
|---|---|---|
| Buds 4: Off 0 (reports 3), ANC 1, Transparency 2 (reports 8, 9), Deep 4, Medium 5, Light 6, Smart 7, Adaptive 11 | OnePlus Buds 4; Nord Buds 3 Pro without Adaptive | Captured and read back on Buds 4; firmware images |
| Flat: Off 0, Transparency 1, Light 2, Deep 3 (+ Smart 4) | Buds Z2, Enco X (Buds Pro) | Vendor model list |
| realme: same bits both ways: Off 01, Transparency 02, Light 04, Deep/ANC 08, Medium 10, Smart 20 | Light, Medium, Deep, Smart: Air8, Air8 Pro, Air7, Air7 Pro, Air6, Air6 Pro, Air 5, Air 5 Pro, N1 Pro, T500 Pro (and its Harry Potter Edition, TechLife T500 Pro), Wireless 5 ANC, Wireless 6 ANC. Light, Medium, Deep: T310, N1. One level: T500, T300, T200, T200x, Wireless 3, Buds Air Pro | Air7 Pro owner confirmed; others vendor list |

**realme (added for 1.3.0).** Every realme entry comes from QuickBuds' `models.json` (checked 2026-12-15), which was built from realme Link 5.8.811's per-model configuration. Its `ancModes` slots are the bits above (mode 1 Off, 2 Transparency, 3 Light, 8 Medium, 4 Deep, 5 noise cancelling, 7 Smart), and its realme `eqPresets` (types 101-104) are `0406` ids 0 Nature Balance, 1 Bass Boost, 2 Clear Vocals, 3 Clear Bass. Those four presets are on every realme model in the table that has an EQ: the 21 above with noise control (all but the Buds Air Pro), plus the T200 Lite, Wireless 3 Neo, Wireless 6 Neo, Wireless 6, Air 3S, Clip and TechLife Buds: 28 in all. The entries that were already in the table (Air7 Pro, Air 5 Pro, T310, T300, T200) match the list; none changed.

**Low latency (game mode)**: offered on the models whose owners confirmed it in QuickBuds' list (`confirmed: game`). On realme (1.3.0, with `06` in the model's status query): T110, T100, T200, T200x, T200 Lite, T300, T310, T500, T500 Pro, Air 5, Air6, Air6 Pro, Air7, Air7 Pro, Air8, Air8 Pro, Wireless 3 and Wireless 5 ANC. On OnePlus and OPPO (1.4.0): Buds 4, Nord Buds 3 Pro, Buds Z2 and Enco Buds2; the other OnePlus / OPPO entries (Buds Pro, Buds, Buds Z, Enco X) have no confirmation and don't get it. The switch id follows QuickBuds' `RowRules.gameModeId`: a model's captured `gameId` (none of ours has one), else `28` when the bitmap has `0x0423` (bit 49), else `06`. The Buds 4's captured bitmap has no `0x0423`, so it uses `06`; for the other three the bitmap decides at connect. The session asks `010D 02 05 <id>`, and the row appears once the reply lists that id. A write is read back 1 s after the buds accept it (they apply it about 1 s after the ack, and the T110, T300 and T310 don't push it); push `05` and `0503` reports follow the same id. Caveat from QuickBuds §16: on the Buds Pro 3 and Nord Buds 4 Pro (not in our table) a `28` write can be acked and still read back `0`, and is refused while no device is audio-connected.

**Touch controls (1.4.0).** Ported from QuickBuds (GPL-3.0): the `fn` bytes and `options` support bits from `GestureConfig.kt`, the per-model rows from `models.json` (`gestures`, `bothHold`, `oneButton`, `oldTrackBytes`), the read and write from `OPPO-PROTOCOL.md` §15 and §21.4. The Controls page shows one menu per gesture and bud, offering only the actions that model's `options` mask allows, under realme Link's / HeyMelody's names:

| Bit | Action | `fn` | Bit | Action | `fn` |
|---|---|---|---|---|---|
| 512 | No action | `00` | 16 | Volume down | `0C` |
| 4 | Play/Pause | `01` | 1024 | Volume control (slide) | `07` |
| 32 | Previous track | `05` (`04` with `oldTrackBytes`) | 2048 | Switch track (slide) | `0A` |
| 64 | Next track | `06` (`05` with `oldTrackBytes`) | 4096 | Switch devices | `0D` |
| 1 | Voice assistant | `03` | 8192 | Game mode | `11` |
| 8 | Volume up | `0B` | | | |

The `fn` values `00 01 03 05 06 07 08 0A 0B 0C 11` are captured on Buds 4 (`8108` diffs after rebinding in HeyMelody); `0D` and the old track bytes are HeyMelody's own map. Gesture codes: 1-6 are `act` 1-6 (single, double, triple tap, hold, slide, extra-long hold), 16-18 the stem-press forms of 1-3.

- **Read:** `0108` after the handshake, on models with rows and bitmap bit 3. A row appears only for a gesture and bud the table holds. A function the model's menu doesn't offer (set in the phone app) shows as "Other" and is never written.
- **Write:** a bud's gesture goes back as the whole table with that bud's slots for that `act` changed in every button group but on-call (`06`): slide can sit in two groups (QuickBuds §15). Holding both buds is one entry, `0401 01 04 01 04 <fn>`, game mode or nothing. Neckbands (`oneButton`) have one button, written as the left bud. A second change builds on the first before its read-back.
- **Read-back:** 600 ms after the ack (QuickBuds waits the same). A refusal (status ≠ `00`; the buds stop at the first refused entry with `02`) puts the menus back to the last read and says so; a function accepted but not kept (Buds 4 store an unsupported `fn` as none) shows what the buds have, with an error. A change not confirmed when the channel closes is sent again after the next connection's table read. A change made on the phone shows at the next read (connect or refresh).
- **T110 (own Seq):** replies are matched on the command, so the read, the write and the read-back work with its own Seq (tested with a fake that answers with its own Seq). QuickBuds report #151 shows its commands: `0105`-`0108`, `0401`, `0403`, `0406`, `0407`, `0416`, `010D`, `010F`, no `0109` / `0205` / `010C`.

| Model | Gestures (per bud unless noted) | Actions |
|---|---|---|
| realme Buds T110, T200 Lite, Air 3S | Double tap, triple tap, hold; hold both earbuds | 637 each: No action, Play/Pause, Previous, Next, Voice assistant, Volume up / down. Hold both: No action, Game mode |
| realme Buds T200x | Double tap, triple tap; hold both earbuds | 637; 8829 (581 + volume up, game mode) |
| realme Buds Air7 Pro, Air8 Pro | Double tap, triple tap | 581 (No action, Play/Pause, Next, Voice assistant); 8801 (+ Game mode) |
| realme Buds Air 5 Pro, T310, T200, T500, T500 Pro (and HP Edition, TechLife), Air6 Pro, Air7, Air8, N1, Clip, TechLife Buds | Double tap, triple tap | 581; 8825 (+ Volume up / down, Game mode) |
| realme Buds T300, Air 5, Air6, N1 Pro | Double tap, triple tap | 581; 12921 (8825 + Switch devices) |
| realme Buds Wireless 3 Neo, 5 ANC, 6 Neo, 6, 6 ANC | One button: single, double, triple press, hold | 8805 each (No action, Play/Pause, Next, Voice assistant, Game mode) |
| OnePlus Buds 4 | Single tap, double tap, triple tap, slide | 516; 8807; 3154531 (AI bits dropped); 3584 (No action, Volume control, Switch track) |
| OnePlus Nord Buds 3 Pro | Single, double, triple tap, extra-long hold | 516; 8807; 8803; 536 (No action, Volume up / down) |
| OnePlus Buds Z2 | Single, double, triple tap, extra-long hold | 612; 613; 613; 4608 (No action, Switch devices) |
| OnePlus Buds Pro | Triple tap | 33 (Voice assistant, Previous) |
| OnePlus Buds, Buds Z | Double tap | 101 (Play/Pause, Previous, Next, Voice assistant; old track bytes) |
| OPPO Enco X | Double, triple tap, slide, extra-long hold | 612; 515; 3584; 4608 |
| OPPO Enco Buds2 | Single, double, triple tap, hold | 516; 8805; 8801; 536 |

Only the T110, T200x, T300, T310, T200, T500, T500 Pro, Air 5, Air6, Air6 Pro, Air7, Air7 Pro, Air8, Air8 Pro, Air 3S, T200 Lite, Clip, Wireless 5 ANC, Buds 4, Nord Buds 3 Pro, Buds Z2, Enco X and Enco Buds2 have `confirmed: gestures` from an owner; the Air7 Pro's owner confirmed the realme writes, and the Buds 4's are captured. The rest come from the vendor apps' menus.

**Touch controls left out (need a capture or more work):** the noise-control hold (gesture codes 11 / 20 / 27 on Buds 4, Nord Buds 3 Pro, Buds Z2, Buds Pro, Enco X and every realme model with `holdMask`): binding it is `fn 08`, but which modes it cycles is a separate mask (`0404 02 <kind> <mask>`, read `010C 02 01`) in each model's noise slots, and the per-bud hold choices; on-call gestures (`btn 06`); the realme Buds Air Pro (`200006`), whose table needs a special read payload and is sparse; options outside the bits above (AI summary and translation, favourite music, zen mode, collect music), "Open app" (a phone-side feature), and volume on the noise-cycle hold, which QuickBuds marks as not offered (T500, Air8, T200x). The OnePlus Buds Pro rows 14 / 15 are text only. The realme Buds Q2s, T100, Wireless 3 and T01 have no rows in the list.

**realme Buds T110 (`062812`).** Battery, firmware, low latency and, from 1.4.0, touch controls: double tap, triple tap and hold on each bud (No action, Play/Pause, Previous track, Next track, Voice assistant, Volume up, Volume down) and holding both earbuds (No action or Game mode), from QuickBuds' `models.json` (`options` 637, `bothHold`; its owners confirmed gestures). Its bitmap (QuickBuds report #151) has no wearing command, so wearing status stays hidden. The T110 answers with its own Seq; the session matches replies on the command. realme Link shows three EQ presets on it (Bass Boost+, Balanced, Bright), but no source has their `0406` ids: QuickBuds lists the T110 and T01 as "three other presets with unknown ids, no EQ until a capture". So the T110 has no EQ control yet, and the driver logs the id it reads (section 5 says how to send it).

**Need a capture (left out):** the T110 and T01 EQ ids; noise and EQ on the realme Buds Q2s, Air 3, Air 3 Neo, T01 and the older Air / Air 2 / Wireless 2 models (no `ancModes` or `eqPresets` in the list); low latency on models without an owner's confirmation (N1, N1 Pro, Air 5 Pro, Wireless 6 family, Clip, TechLife Buds, Buds Air Pro).

Phase 2 can import QuickBuds' full model list, which is GPL-3.0 and so licence-compatible, with attribution. It was built from the vendor apps' configuration, which is why this phase carries only the handful of models with the clearest evidence.

### Not in phase 1

The noise-control hold and on-call gestures (single-choice gestures arrived in 1.4.0), switches other than low latency (`010D` / `0403`), custom EQ and BassWave (`0418`, `041B`), dual connection, find my earbuds (`0400`), the batch query `012F`, and a Smart ANC level shown as a sub-label. All are documented in the same source and can be added the same way: a payload, a decoder, a test and a session intent.

---

## 1b. Research: Nothing and CMF

Nothing's earbuds and headphones and those of its CMF sub-brand share one protocol, the one the Nothing X app speaks. The core is in `OpenSoundLink/Brands/Nothing/`, tested like the OPPO core; phase 2 wired it into the app.

### Sources

All checked on 2026-12-16 from GitHub (Codeberg was not reachable from the research machine).

| Source | Licence | What it gives |
|---|---|---|
| [Gadgetbridge](https://github.com/Freeyourgadget/Gadgetbridge) `service/devices/nothing/`, `devices/nothing/` (GitHub mirror, snapshot of 2024-12-22) | AGPL-3.0, documentation only | Framing with the control word, CRC, reply rule, battery, noise-control values for Ear (1), Ear (2), Ear (stick) and CMF Buds Pro 2, their Bluetooth names, and a quoted ack frame |
| [BudsLink](https://github.com/maniacx/BudsLink) `src/lib/devices/nothingBuds/` | GPL-3.0 | Command table, the 0xC01C model id, and a config per model (22 of them): noise-control values, EQ ids, which models use CMF listening modes |
| [EarA](https://github.com/oneydef/EarA-linux) `eara/protocol.py`, `eara/models.py`, `LINEUP.md`, `tests/` | GPL-3.0 | A parser, a model table, an Ear (a) used end to end, captured Ear (a) writes, a captured CMF Buds Pro 2 reply, and CMF Buds 2 and Ear (3) reports |
| [something-x](https://github.com/SoaOaoS/something-x) `nothing_app/protocol.py` | MIT | Activation (0xC001 → 0xF001), earphone (wear) status 0xC00A and its bits from the vendor app, CMF listening modes; used on an Ear (2) |
| [nada](https://github.com/chukfinley/nada) `docs/PROTOCOL.md`, `protocol/` | MIT | The vendor app's frame constants (`MASK_RSP_CODE`, `MASK_CRC`, …), a command table, and noise-control reports measured on a CMF Buds 2 Plus |
| [ear (web)](https://github.com/radiance-project/ear-web) `res/js/` | AGPL-3.0, documentation only | The most-used open client: per-model EQ and listening-mode buttons, noise-control values, report aliases |

No code was copied. The core is our own Swift written from these byte layouts. Each layout has a unit test, and the captured frames are test vectors.

### Transport

- **Bluetooth Classic RFCOMM**, service `AEAC4A03-DFF5-498F-843A-34487CF133EB`. Every source uses this UUID for every model, CMF ones included: Gadgetbridge, BudsLink, EarA, nada and ear (web) open it by UUID. EarA and something-x mention channel 15, or 16 on newer CMF models. The channel number comes from SDP, which IOBluetooth looks up from the UUID.
- No other service carries the protocol: plain SPP is never tried, and the session doesn't need the OPPO core's silent-link fallback.
- Brand detection: the UUID first, then the name. A name counts if it starts with "Nothing Ear", "Nothing Headphone", "CMF Buds", "CMF Headphone" or "CMF Neckband", or is a whole "Ear (…)" name like "Ear (2)" and "Ear (stick)". The bare SPP UUID is never evidence.

### Framing

```
55 <control u16 LE> <command u16 LE> <length u16 LE> <fsn> <payload> [<crc u16 LE>]
```

- CRC-16/MODBUS (reflected poly 0x8005, init 0xFFFF; some sources call it ARC or "ANSI") over every byte from `55` to the end of the payload, present when control bit `0x20` is set. The core's encoder reproduces EarA's two captured Ear (a) writes byte for byte (`55 60 01 0F F0 03 00 CB 01 07 00 C5 AF`).
- Control: we send `0x0160` (bytes `60 01`): CRC `0x20`, `0x40`, device type 1 (TWS headset) in `0x0F00`. That's what the vendor app, ear (web), BudsLink, EarA, nada and something-x send. In a reply, the low 5 bits are a response code (0 = accepted); the session treats any other value as a refusal.
- Command: requests are `C0xx` (read) and `F0xx` (write). The reply carries the same command with bit 15 cleared (`C007` → `4007`, `F00F` → `700F`) and echoes the FSN. Pushes from the buds keep bit 15 (`E001`, `E002`, `E003`).
- FSN: 1…250, then 1 again. No escaping and no ACK layer. The open clients keep one request in flight, and so does the session, with a 1 s reply timeout and 2 retries.
- Quirk: CMF Buds Pro 2 firmware can checksum only a reply's payload (EarA has a captured battery reply that does). The parser accepts that on replies only. Any other bad CRC drops the frame and resyncs one byte later.

### Commands the core uses

| Function | Request | Reply / push | Sources |
|---|---|---|---|
| Protocol version | `C001` | `4001` ASCII, e.g. "4.0" | B S N |
| Activation | `F001`, sent only after `4001` arrives | `7001` | B S |
| Model id | `C01C` | `401C <id u16 LE>`: `55 B1` = B155 | B N |
| Battery | `C007` | `4007` / push `E001`: `<count> (<part> <raw>)…`; part 2 left, 3 right, 4 case, 6 single (headphones); level `raw & 7F`, charging `raw & 80` | all |
| Wear status | `C00A` | `400A <count> (<part> <status>)…`; status bit 2 = in an ear (bit 0 in the case, bit 7 connected). Push `E002` carries stale data for the other bud, so it only triggers a re-read | S N; push G S |
| Noise control get | `C01E` | `401E` / push `E003`: `(<group> <value> 00)…`; group 01 = mode in effect, group 02 = the ANC level it returns to | all; measured by N |
| Noise control set | `F00F 01 <mode> 00` | `700F` | all; captured by E |
| Mode values | High `01`, Mid `02`, Low `03`, Adaptive `04`, Off `05`, Transparency `07`; a report may also say `00` for Off and `FE` for Transparency (W) | | all |
| EQ preset | `C01F` / `F010 <id> 00` | `401F <id>` | B W (get also E S N) |
| CMF listening mode | `C050` / `F01D <id> 00` | `4050 <id>` | B S W |
| Firmware | `C042` | `4042` ASCII | B E S N W |

Init order: protocol version → activation (only if the version was answered) → model id → queued user changes → battery, noise mode, EQ preset, wear status, firmware. After that the buds push battery and noise changes. The session re-reads the battery every 5 minutes to keep the channel from idling, and reads the mode back after every write, because an acknowledged write proves nothing: nada found the firmware acknowledges writes it then ignores. No source names a settle delay; the live timing waits 300 ms after the channel opens, like the Sony and OPPO sessions.

Plain "Noise cancelling" (the pill and the ⌥⌘A cycle) has no byte of its own: the session sends the level the buds last reported in group 02 when the model has it, else the model's first level. Nothing's Adaptive (`04`) is an ANC strength the buds pick, so it maps to `noiseCancelling` at level `.automatic`, not to the `.adaptive` mode, which means switching between ANC and transparency.

### Model differences

The buds don't describe their modes, and models differ: Ear (1) has only High and Light, Ear (stick) and Ear (open) have no noise cancelling, and CMF models carry their presets as "listening modes" on another command with other ids. So noise control and EQ come from a table (`NothingModelCatalog`), keyed by the model id from `C01C`. When the buds don't answer `C01C`, the Bluetooth name is used instead. An id the table doesn't know means an unknown model even when the name matches one: three different model ids all ship as "CMF Buds Pro 2". An unknown model still gets battery, wear status and firmware, but no noise or EQ controls.

| Model | Ids | Bluetooth name | Noise control | EQ | Evidence |
|---|---|---|---|---|---|
| Nothing Ear (1) | B181 | Nothing ear (1) | High, Light, Transparency, Off | Nothing presets | Gadgetbridge (High/Light/Off/Transparency), BudsLink, EarA (no Adaptive), ear (web) |
| Nothing Ear (2) | B155 | Ear (2) | High, Mid, Low, Adaptive, Transparency, Off | Nothing presets | Used on hardware with something-x (High, Off, Transparency, activation); Gadgetbridge, BudsLink, ear (web) |
| Nothing Ear (stick) | B157 | Ear (stick) | none | Nothing presets | Gadgetbridge and EarA: no ANC |
| Nothing Ear (a) | B162, B183 | Nothing Ear (a) | full | Nothing presets | EarA's end-to-end device, with captured writes; BudsLink (both ids), ear (web) |
| Nothing Ear (open) | B174 | Nothing Ear (open) | none; no wear sensor | Nothing presets | BudsLink, EarA, ear (web) (no in-ear read) |
| Nothing Ear (3) | B173 | Nothing Ear (3) | full | Nothing presets | EarA's captures from an owner; BudsLink, ear (web) |
| CMF Buds Pro 2 | B172, B187 | CMF Buds Pro 2 | full | listening modes | Gadgetbridge (name, light ANC and transparency), BudsLink (both ids), EarA (captured reply), something-x, ear (web) |

Nothing presets (`F010`): Balanced `00`, Voice `01`, More Treble `02`, More Bass `03`. Sources disagree here: ear (web)'s code and BudsLink use Voice `01` and More Bass `03`, while EarA, something-x and nada use More Bass `01` and Voice `03`. Those three agree with a comment in ear (web) that its own code contradicts. The core follows the code, which sends and reads these ids in working clients, and the first thing to check on real earbuds is which is right. CMF listening modes (`F01D`): Dirac Opteo `00`, Rock `01`, Electronic `02`, Pop `03`, Enhance Vocals `04`, Classical `05`, the same in BudsLink, something-x and ear (web). The Custom (`05` / `06`) and Advanced (`06`) slots are left out of the list; when the buds report them, the UI shows "Custom".

**Phase 2 candidates** (same protocol, but each layout rests on one source or the sources disagree):

- Nothing Ear (2024, B171): BudsLink and ear (web) list the full table, but nobody reports trying it.
- CMF Buds 2 Plus (B184): nada measured High and Transparency, but sources disagree on its EQ command (nada `F010`, BudsLink and ear (web) `F01D`).
- CMF Buds 2 (B179 / B197): EarA confirmed High, Off and Transparency. CMF Buds (B168), Buds 2a (B185) and Buds Neo (B193): BudsLink gives a single ANC value `04`, which is Adaptive elsewhere.
- CMF Buds Pro (B163, named "Buds Pro"), Ear (3a) (B190), CMF Neckband Pro (B164), Ear (3) B201, CMF Buds Pro 2 B195, CMF Clip Pro (B189).
- Headphones: Nothing Headphone (1) (B170), (1) Pro (B192), (a) (B186 / B198), CMF Headphone Pro (B175). They report one battery (part 6), which the core already parses into `single`.

### Not in phase 1

In-ear detection on/off (`C00E` / `F004 01 01 <on>`), gestures (`C018` / `F003`), find my earbuds (`F002`), low-latency mode (`C041` / `F040`), personalised ANC (`C020` / `F011`), bass enhance (`C04E` / `F051`), spatial audio (`C04F` / `F052`), custom and advanced EQ (`C044` / `F041`, `C04C`–`C04D` / `F04F`–`F050`), dual connection (`C027`, `C028`), ear-tip fit test (`F014`, push `E00D`), the case LEDs of Ear (1), setting the clock (`F00A`), and the serial number (`C006`) with the SKU table that EarA and something-x use to identify a model when `C01C` isn't answered. All are documented in the sources above and can be added the same way: a payload, a decoder, a test and a session intent.

`HeadsetDriver.swift` gained only the `.nothing` brand case and its detection rule. No new capability fields were needed.

---

## 1c. Research: Anker Soundcore

Anker's Soundcore earbuds and headphones share one RFCOMM protocol, the one the Soundcore app uses. The control channel is easy to reach. The hard part is that each model lays out its state differently.

### Sources

| Source | Licence | What it gives |
|---|---|---|
| [OpenSCQ30](https://github.com/Oppzippy/OpenSCQ30) `lib/src/devices/soundcore/` (commit `b9d2bab`, checked 2026-12-16) | GPL-3.0-or-later | A complete implementation for about 40 models: framing, a state parser and the writes for each model. Its tests replay state packets recorded from real devices (from GitHub and Flathub issues), and `tools/soundcore-device-faker` has a state per model |
| [QuickBuds](https://github.com/spizganed/QuickBuds) `docs/SOUNDCORE-PROTOCOL.md`, `core/src/soundcore/models.rs` (commit `da2cb83`, checked 2026-12-16) | GPL-3.0 | A port of OpenSCQ30 that puts each model's state in one table of field offsets. Its author tested it on a Space A40. Used here to cross-check the offsets |
| Gadgetbridge | AGPL-3.0 | Not used. OpenSCQ30 covers more models and its licence allows porting |

OpenSCQ30 is GPL-3.0-or-later, so the core in `OpenSoundLink/Brands/Soundcore/` is a port of it with attribution: each file header credits it, and README credits it. Every offset in the model table was checked in Python against the recorded packets, and the unit tests replay those same packets.

### Transport

- **Bluetooth Classic RFCOMM.** One long-lived channel; the buds push battery and sound-mode changes at any time.
- Vendor SDP service `0CF12D31-FAC3-4553-BD80-D6832E7xxxxx`: the last 5 hex digits name the model, for example `…2E7B3936` on a Space A40. OpenSCQ30 matches the UUID with a mask over its low 20 bits.
- Plain SPP `00001101-…` is used only when the device lists no vendor service (OpenSCQ30's fallback; the Liberty 2 Pro+ only has SPP). QuickBuds found that a Space A40 that lists the vendor service sends no state over SPP. An empty SDP list gives no candidates, because the vendor UUID's suffix can't be guessed. The adapter has to run an SDP query first: OpenSCQ30 notes that macOS fills the SDP cache only after the device's info pane in System Settings has been opened.
- Detection uses the vendor UUID prefix first, then the name: "Soundcore …", "Anker Soundcore …", or a series name followed by a model ("Liberty 4 NC", "Space A40", "Life Q30"). A bare "Life" or "Space" is not evidence, and neither is plain SPP.
- No settle delay: OpenSCQ30 sends the state request as soon as the channel opens. It resends a request twice (after 0.5 s and 1 s). The core uses the shared policy: 1 s, at most 2 retries.

### Framing

```
<direction 5> <command 2> <length u16 LE> <body> <checksum>
```

The survey's summary (host `08 EE 00 00 00`, buds `09 FF 00 00 01`, `cmd16 len16 payload sum8`) is right, with one correction: the length counts the **whole frame**, direction and checksum included (body + 10), not the payload.

- The checksum is the sum of every byte before it, direction included, mod 256. Only the Motion+ speaker (A3116) sends no checksum; it isn't covered.
- There is no escaping, no sequence number and no ACK layer. The buds answer each request with a frame of the same command; writes get an empty one.
- Example: `08 EE 00 00 00 01 01 0A 00 02` asks for the state.
- The parser looks for the buds' direction header and waits for the whole frame. It drops a frame with a bad checksum or an impossible length and resyncs on the next header.

### Commands the core uses

| Function | Request | Reply / push |
|---|---|---|
| State (the handshake) | `01 01` | `01 01 <state>`, laid out per model (below) |
| Firmware and serial | `01 05`, only when the state matches no table entry | `01 05 <1 or 2 versions "04.19"> <serial, 16 chars>` |
| Battery | — | Push `01 03 <level>` (headphones) or `<L> <R>`; newer firmware adds 1 or 2 bytes (a Space A40 sends 3). The scale is per model |
| Charging | — | Push `01 04 <01 = charging>`, 1 byte or L R |
| Sound modes | `06 81 <the whole group>` with the fields we change; the buds answer with an empty `06 81` | Push `06 01 <group>` |
| EQ preset | `02 81 <id u16 LE> <bands × channels>`; a band byte is tenths of a dB + 120; 10-band models add the hidden bands 0 and −12.0 dB | Empty `02 81` |
| TWS status | — | Push `01 02`, ignored |

Init: the state request; the model comes from the serial number in it (16 characters that start with the model number, `3936…`). If no table entry matches, the core sends `01 05` for the firmware and serial. Then it sends queued changes. The core reads the state back after every write, because an empty answer is not proof, and re-reads it every 5 minutes, because the case battery comes only with the state.

There is **no wear report**: Soundcore has only a wear-detection *setting* (`01 81`), so `wear` stays nil.

### Model differences (the hard part)

Every model puts battery, firmware, serial, EQ and the sound-mode group at different offsets in the state. The battery scale differs (0–5, 0–10, 0–100), the sound-mode group is 4–8 bytes with its own meaning per model, and the EQ write takes one of several shapes. So everything comes from a table (`SoundcoreModelCatalog`), keyed by the serial number in the state. The vendor UUID suffix and the exact name give a hint before the state arrives. A model missing from the table still shows its firmware version, but no battery (its offsets and scale are unknown), no noise control and no EQ.

Phase 1 has 5 entries. Each has a state packet recorded from that model:

| Entry (model numbers) | State offsets | Noise control | EQ | Evidence |
|---|---|---|---|---|
| Life Q30 (A3028; Life Tune A3029 shares the layout) | battery 0 (level, charging; 0–5), EQ 2, modes 35 (4 bytes), firmware 39, serial 44 | Off, Transparency, NC: byte 0 only; byte 1 (transport / outdoor / indoor) is kept | 22 presets, `02 81`, 1 × 8 | Two user packets (OpenSCQ30 GitHub #141, Flathub #34), plus a recorded Q30 battery push |
| Space Q45 (A3040) | level 0 (0–5, no charging byte), firmware 2, serial 7, modes 49 (6) | Adds NC Automatic (ANC mode byte 3: 0 manual, 1 adaptive). Two-step writes | Not offered: the write carries HearID | OpenSCQ30's "known good" packet |
| Space A40 (A3936) | L R Lc Rc 2 (0–5), firmware 6 (×2), serial 16, modes 117 (6), case 124 (0–10) | NC Light / Medium / Deep = weak / moderate / strong (byte 1 high nibble 1–3), plus Automatic | Not offered | Known-good packet, GitHub #157, QuickBuds on hardware |
| Liberty 4 NC (A3947) | L R Lc Rc 2, firmware 6, serial 16, modes 126 (7), case 139 (0–5) | NC and NC Automatic; its transport mode shows as NC. Two-step writes | Not offered | Known-good packet |
| Life P3 (A3939), Life Note 3 (A3933) | L R Lc Rc 2, firmware 6, serial 16, EQ 32, modes 116 (4), case 125 (optional tail) | Off, Transparency, NC | 22 presets, `02 81`, 2 × 10 | A recorded Life P3 packet |

How the modes map: byte 0 of every group is 0 NC, 1 transparency, 2 normal (Off). Plain Noise Cancelling sets manual mode on models that have an ANC mode byte and keeps the strength. The 1–5 manual strengths of the Q45 and Liberty 4 NC don't map onto `HeadsetNoiseLevel`, so they're kept as they are and not offered (phase 2 extra). The Q45 and Liberty 4 NC take an NC sub-mode only while NC is already on (OpenSCQ30 `MigrationSteps`), so the core switches to NC first and then sends the sub-mode in a second write. A sound-mode or EQ value outside the known ones is never sent.

No `HeadsetDriver` capability fields were added: the brand case `.soundcore` and its detection rule are the only changes to `Brands/Common`.

### Phase-2 candidates and what's not in phase 1

- **Models:** Life Q35 (A3027; same layout as the Q30 in OpenSCQ30's code, but no recorded packet), Liberty 4 (A3953; a variable-length gap in its state), P40i (A3955; no recorded packet), Liberty 4 Pro (A3954; 0–100 battery), Space One (A3035), Liberty 5 (A3957), Liberty 3 Pro (A3952), Liberty Air 2 Pro (A3951), and the rest of OpenSCQ30's list. Add each with a recorded packet and a test that replays it. QuickBuds' `models.rs` is a compact cross-check.
- **EQ on HearID models** (Q45, A40, Liberty 4 NC): the `03 87` write repeats the HearID block from the state, whose layout is per model. Custom EQ bands.
- Manual ANC strength 1–5, transparency mode and level, wind-noise reduction, button actions (`04 81`), the noise-control cycle (`06 82`), auto power off (`01 86`), LDAC (`01 FF`), dual connection (`0B xx`), gaming mode, touch tone and the other one-byte settings. All are documented in the same sources.

---

## 1d. Research: Samsung Galaxy Buds

Samsung's Galaxy Buds speak one RFCOMM protocol, the one the Galaxy Wearable app uses, in two framings: the 2019 Galaxy Buds have their own, and every model since the Buds+ shares the other. The core is in `OpenSoundLink/Brands/Samsung/`, wired into the app like the others.

### Sources

All checked on 2026-12-16 from GitHub (Codeberg was not reachable from the research machine).

| Source | Licence | What it gives |
|---|---|---|
| [GalaxyBudsClient](https://github.com/timschneeb/GalaxyBudsClient) `GalaxyBudsClient/Message/`, `Model/` (commit `591e724`) | GPL-3.0 | The most complete client, from decompiling the vendor app: framing, CRC, message ids, a feature table and the service UUID per model, the status decoders, the device ids, and the writes. `GalaxyBudsClient.Tests/TestData/ExtendedStatusUpdate/` has an extended status captured from 8 models (Buds, Buds+, Live, Pro, Buds2, Buds2 Pro, FE, Buds4 Pro), with the decoded values its tests expect |
| [BudsLink](https://github.com/maniacx/BudsLink) `src/lib/devices/galaxyBuds/` (commit `9c527ef`) | GPL-3.0 | An independent client: the same ids and layouts, the status request (an empty `0x61`), the device-id service UUID decoded per model, plain SPP for every model since the Buds+ |
| [QuickBuds](https://github.com/spizganed/QuickBuds) `docs/SAMSUNG-PROTOCOL.md` (commit `da2cb83`) | GPL-3.0 | A port of GalaxyBudsClient with the open doubts listed; it decodes all 8 captures. Untested on hardware |
| [Gadgetbridge](https://github.com/Freeyourgadget/Gadgetbridge) `service/devices/galaxy_buds/` (GitHub mirror, snapshot of 2024-12-22) | AGPL-3.0, documentation only | An independent implementation of both framings, the CRC, the battery offsets in `0x60` and `0x61`, and the writes `0x78`, `0x80`, `0x83`, `0x86`, `0x90`, `0x98` |

GalaxyBudsClient is GPL-3.0, so the core is ported from it with attribution: each file header credits it, and README credits it. The other three were cross-checks. Every capture was checked in Python (CRC, size, and each field the core reads against GalaxyBudsClient's expected values), and the unit tests decode the same frames. The letters C (GalaxyBudsClient), L (BudsLink), Q (QuickBuds), G (Gadgetbridge) and X (a capture) mark the sources that agree, as in `SamsungCommands.swift`.

### Transport

- **Bluetooth Classic RFCOMM.** One long-lived channel; the buds push their status at any time.
- The services, which the sources don't fully agree on:
  - Buds2 and later: `2E73A4AD-332D-41FC-90E2-16BEF06523F2` (C, Q). Gadgetbridge opens plain SPP on Buds2 and Buds2 Pro, and BudsLink on every model since the Buds+.
  - Buds+, Buds Live, Buds Pro: plain SPP `00001101-…` (C, G, L).
  - Galaxy Buds (2019): `00001102-0000-1000-8000-00805F9B34FD` (C, G, L). Note the `34FD`: it is not on the Bluetooth base UUID.

  The transport tries `2E73A4AD…` first and plain SPP only when the buds don't list it (the rule `RFCOMMTransport` applies to every brand). A link that stays silent for 8 s moves on to the next service (`onSilentLink`, as for OPPO), so a Buds2 that turns out to talk only on SPP still connects.
- **Device-id service.** The buds list a service `D908AAB5-7A90-4CBE-8641-86A553DB<id>` whose last 4 hex digits are their device id (model and colour), e.g. `…0146` for a grey Buds2 Pro (C, L; GalaxyBudsClient's parse of it has a bug, BudsLink's works). It names the model even after the buds are renamed, which Buds2 and later allow. Discovery reads it from the SDP records by its prefix, like Soundcore's vendor UUID.
- **Detection:** `2E73A4AD…` or a device-id service first, then a name that starts with "Galaxy Buds" followed by more than " (": "Galaxy Buds+ (A1B2)", "Galaxy Buds2 Pro (D3F1)". Plain SPP is never evidence. A device that lists the 2019 service isn't taken at all, and neither is the bare "Galaxy Buds (…)" name: that model's framing isn't driven. The name rule comes after Sony's, so a Sony headset never matches it.

### Framing

```
FD <header u16 LE> <id> <payload> <crc u16 LE> DD      Buds+ and later
FE <type> <size>   <id> <payload> <crc u16 LE> EE      Galaxy Buds (2019)
```

- size = 1 (id) + payload + 2 (CRC); a frame is size + 4 bytes. In the 2-byte header the size is the low 10 bits; `0x2000` marks a fragment (firmware, dumps), which the parser drops. The legacy type byte is 0 from the phone and 1 from the buds (X).
- Header bit `0x1000`: GalaxyBudsClient sets it for a response but reads it as a request, and the captures show it set on some models' pushes and clear on others' (`0x0C00` on the Buds Pro). We send it clear, as Gadgetbridge does, and ignore it.
- **CRC-16/XMODEM** (polynomial 0x1021, init 0, not reflected, no final XOR) over the id and the payload, low byte first (C, G, Q, X). The survey's "CRC-16/XMODEM" (section 2) is right; GalaxyBudsClient calls it `crc16_ccitt`, but its table (0, 0x1021, …) and init 0 are XMODEM. Its comment example (`61 … 13`, CRC `0F F3`) and QuickBuds' Find frame `FD 03 00 A0 EA B5 DD` are test vectors, and all 8 captures check.
- No escaping, no sequence number and no ACK layer. The parser waits for the whole frame, takes several frames from one read, and drops a frame with a bad size, end byte or CRC, resyncing one byte later (a start byte can occur in a payload).

### Messages the driver uses

| Function | Phone → buds | Buds → phone | Sources |
|---|---|---|---|
| Extended status | empty `0x61` asks for it | `0x61`, laid out per model (below); pushed on connect and on changes | C G L Q X; request L |
| Status | — | `0x60 <rev> <L> <R> <coupled> <main> <placement> <case> [<charging>]` | C G L Q |
| Manager info | `0x88 01 01 22` (client type 1, Android SDK 34), once per link after the first `0x61` | — | C L (Q sends type 2) |
| Noise control, Buds Pro and later | `0x78 <mode>`: 0 off, 1 ANC, 2 ambient, 3 adaptive | ack `0x42 78 <mode>`, push `0x77 <mode>` | C G L Q |
| ANC level, Buds Pro and FE | `0x83 <0 low, 1 high>` | ack `0x42 83 <level>` | C G L |
| Ambient sound, Buds+ | `0x80 <0, 1>` | push `0x81 <0, 1>` | C G L Q |
| ANC, Buds Live | `0x98 <0, 1>` | ack `0x42 98 <v>`, push `0x9B <v>` | C G L Q |
| EQ preset | `0x86 <id>`: 0 off, 1 Bass Boost, 2 Soft, 3 Dynamic, 4 Clear, 5 Treble Boost | ack `0x42 86 <id>` | C G Q (BudsLink's `0x56` is a slip) |
| Touch lock, Buds+, Live, Pro | `0x90 <1 locked, 0>` | ack `0x42 90 <v>`, push `0x91 <v>` | C G L |
| Refusal | — | `0x51 <id> <result>`, 0 = success | C Q |

In the statuses, battery is 0–100 per bud and for the case; 0 or above 100 means not known (the Buds+ capture has a case of 101, the FE and Buds4 Pro ones a case of 0 while worn). Placement is a nibble per bud, high = left: 0 not connected, 1 worn, 2 out and not worn, 3 in the case, 4 in the closed case (C L Q X). Charging: bit 4 left, bit 2 right, bit 0 case (C Q; no capture shows it set).

Init: wait 300 ms after the channel opens, then send the status request unless the buds already pushed their status. The first `0x61` completes the handshake; the session answers it with MANAGER_INFO, then sends queued changes. After that the buds push `0x60` on changes and `0x61` now and then; the session asks again every 5 minutes, which also keeps the channel from idling. A write is answered by an acknowledgement carrying the value in force (which may be the old one), a refusal, or the matching push; one write is in flight at a time, resent after 1 s at most twice (a write sets a value, so a resend is harmless), and an unanswered noise change is reverted. A status that arrives while a noise change is on its way is held back, as in the other drivers.

### Model differences

The buds don't describe themselves: the extended status puts each field at a per-model offset, and models switch noise control with different messages. So noise control, EQ, touch lock and charging come from a table (`SamsungModelCatalog`), keyed by the device id and else by the longest model name part the Bluetooth name contains ("Buds2 Pro" before "Buds2"). An id the table doesn't know means an unknown model even when the name matches one. An unknown model still gets the bud and case batteries and in-ear status, from the head every layout since the Buds+ shares (`[2]` L, `[3]` R, `[6]` placement, `[7]` case), but no charging flags and no noise, EQ or touch-lock controls.

The table holds the 7 models with a captured extended status. Offsets are into the `0x61` payload, `[0]` being the revision:

| Model | Device ids | Noise control (status offset) | ANC levels | EQ | Touch lock | Charging | Evidence |
|---|---|---|---|---|---|---|---|
| Galaxy Buds+ (SM-R175) | 0102–010A | Ambient on / off (`[8]`) | — | `[11]` | `[12]` | — | X rev 13; C G L Q |
| Galaxy Buds Live (SM-R180) | 0116–011C | ANC on / off (`[12]`) | — | `[9]` | `[10]` | — | X rev 9; C G L Q |
| Galaxy Buds Pro (SM-R190) | 012A–012D | Off, ANC, ambient (`[12]`) | low / high (`[24]`) | `[9]` | `[10]` | — | X rev 10; C G L Q |
| Galaxy Buds2 (SM-R177) | 0139–0141, 3801 | Off, ANC, ambient | — | `[9]` | gesture field | `[36]` and `0x60`, from rev 10 | X rev 10; C L Q |
| Galaxy Buds2 Pro (SM-R510) | 0145–0148 | Off, ANC, ambient | — | `[9]` | gesture field | `[43]` and `0x60`, from rev 11 | X rev 13; C L Q |
| Galaxy Buds FE (SM-R400N) | 014A–014B | Off, ANC, ambient | low / high (`[24]`) | `[9]` | gesture field | `0x60` only | X rev 2; C L Q |
| Galaxy Buds4 Pro (SM-R640) | 0167–0169 | Off, ANC, ambient, adaptive | — | `[9]` | none | `[43]` and `0x60` | X rev 4; C (adaptive), L Q |

- **ANC levels** map to `light` (low) and `deep` (high); plain "Noise cancelling" sends only `0x78 01` and shows the level the buds last reported. A level sends `0x78 01` and then `0x83`.
- **Adaptive** maps to the `.adaptive` mode: the buds move between ANC and ambient sound themselves. Only the Buds4 generation has it in GalaxyBudsClient's feature table; its decoder treats the Buds3 the same way, but nothing else does, so the Buds3 stay out of the table.
- **Touch lock** is offered only where it is one byte (Buds+, Live, Pro; 1 = locked). From the Buds2 on, the lock is bit 7 of a gesture bit field (bit 7 clear = locked; X shows `0x3F` locked on the Buds2) and the write carries every gesture flag (GalaxyBudsClient's `LockTouchpadEncoder`), where Gadgetbridge still writes one byte. The Buds4 have no lock bit. The sources disagree on that write, so it waits.
- **Charging** comes from `0x60` byte 7 on the models GalaxyBudsClient's feature table gives it, from the revision it names, and from the extended-status tail where its offset is clear. GalaxyBudsClient calls the FE tail approximate, and the FE capture has `0x1D` where it expects a bool, so the FE's tail isn't read.
- **EQ**: the same 6 ids on every model since the Buds+. An id above 5 (custom EQ on later models) shows as "Custom".

**Candidates** (same protocol, but each lacks a capture or rests on one source):

- Galaxy Buds3 (SM-R530, 014D–014E) and Buds3 Pro (SM-R630, 0154–0155): GalaxyBudsClient's decoder only, no capture; whether they take adaptive (`0x78 03`) is unsettled.
- Galaxy Buds3 FE (SM-R420, 015B–015C), Buds Core (SM-R410, 0142–0143): GalaxyBudsClient decodes them as the FE, which it calls approximate.
- Galaxy Buds4 (SM-R540, 0163–0164): Buds4 Pro layout, no capture.
- Galaxy Buds (2019, SM-R170, 0101): fully documented (C G L Q X) but in the legacy framing, whose parser and encoder are in the core and tested on its capture. Its status has a wear byte (left and right per GalaxyBudsClient's code, swapped in its notes), ambient sound with voice focus and an EQ in two sets. Detection excludes it until it is added.

### Not in this driver

Ambient sound volume (`0x84`) and the custom ambient sound (`0x82`), the Buds2-and-later touch lock and gesture switches (`0x90` with all flags), touchpad actions (`0x92`), noise controls on one earbud (`0x6F`), voice detect (`0x7A`, `0x7B`), find my earbuds (`0xA0`, `0xA1`, `0xA6`), game mode (`0x85`), 360 audio, custom EQ, firmware and serial numbers, and the time sync. All are documented in the sources above and can be added the same way: a payload, a decoder, a test and a session intent.

`HeadsetDriver.swift` gained only the `.samsung` brand case, Samsung's service in `knownServiceUUIDs` and its two detection rules. No new capability fields were needed: touch lock is a `HeadsetSetting` extra (`samsung.touchLock`, a toggle on the Controls page), which scenes save like any other.

---

## 1e. Research: Bose

Bose headphones and earbuds speak one protocol, BMAP, over Bluetooth Classic RFCOMM. The framing has not changed from the QC35 to the QC Ultra generation. What changed is how noise cancelling is controlled: levels on the QC35, an 11-step scale on the NC 700, stored audio modes from the QC45 on.

### Sources

| Source | Licence | What it gives |
|---|---|---|
| [based-connect](https://github.com/Denton-L/based-connect) (Denton-L, checked 2026-12-16) | GPL-3.0 | The original reverse engineering, on the QC35: the session opener, product id, firmware, battery, noise levels, auto-off, voice prompts, pairing. Linux (BlueZ), channel 8 hard-coded |
| [bose-rfcomm](https://github.com/kaledcorona/bose-rfcomm) `REFERENCE.md`, `docs/PROTOCOL.md`, `docs/BMAP.md` (checked 2026-12-16) | Tools MIT, documentation CC BY 4.0 | A specification observed on a QC35, Sport Earbuds, QC Earbuds II and QC Ultra Headphones: operators and refusal codes with the vendor's names (read from the official app), the product-id table, the function mask, battery records, the noise registers, the mode table and mode switching, and the finding that the RFCOMM channel differs per model |
| [bosectl](https://github.com/aaronsb/bosectl) (Aaron Bockelie, checked 2026-12-16) | MIT | Per-model configs confirmed on hardware (QC35 II, NC 700, QC45 on macOS through IOBluetooth, QuietComfort Headphones, QC Ultra Headphones 2nd Gen, QC Ultra Earbuds 2nd Gen), conformance cases with the exact bytes, captures, and the NC 700's notification setup |
| [BoseBar](https://github.com/mschoenbein/bosebar) (Markus Schönbein, checked 2026-12-16) | MIT | A native Swift macOS menu-bar app for the QuietComfort Headphones (2023): how macOS reaches the channel (SPP's SDP record), mode switching answered with Processing, the 500 ms of chatter after the channel opens |
| [python-bmap](https://github.com/prototux/python-bmap) | Apache-2.0 | A small early client; nothing beyond the above |
| [airbose](https://github.com/xarmaq/airbose) (NC 700, Android) | AGPL-3.0 | Not used |
| Gadgetbridge (Bose support, QC35 / NC 700) | AGPL-3.0 | Not used (and its home, codeberg.org, is not reachable from the build sandbox) |

Other GitHub projects (jpita/bose-headphones-control, Alexma03/open-headset-control, safakkizkin/modebar, all MIT) build on bosectl's findings and add nothing the driver needs. The core in `OpenSoundLink/Brands/Bose/` is our own code: byte layouts re-implemented from these sources, which each file header credits.

### Transport

- **Bluetooth Classic RFCOMM, the Serial Port Profile service.** BMAP answers on the device's SPP channel on every model in the sources: channel 8 on the QC35, QC45 and NC 700, 8 or 9 on the QuietComfort Headphones, 1 or 2 on the QC Ultra generation. Hard-coding channel 8 (based-connect) is wrong for the newer models.
- Bose's vendor service `00000000-DECA-FADE-DECA-DEAFDECACAFF` is listed on every model, but it is **not** the control channel: on the NC 700 its channel only repeats a status beacon (`ff 55 02 00 ee 10`) and ignores commands (bosectl); on the QC Ultra models it sits on channel 14, where BMAP doesn't answer (bose-rfcomm). The QC Ultra generation adds two more vendor services (channels 22 and 24; 24 is probably firmware update and must not be probed) and Qualcomm's GAIA services.
- So the app opens SPP and only SPP (`RFCOMMTransport` gets `[SPP]`, so its "SPP only when nothing else is listed" rule never skips it). macOS exposes SPP's channel through the device's cached SDP record; when the cache is empty the transport runs an SDP query, as BoseBar does. The QC Ultra Headphones list two SPP records (channels 1 and 2); IOBluetooth returns one, which needs checking on hardware.
- Detection: the vendor UUID first (it is Bose's own), then the name "Bose …" after Sony's name rule. Bose's speakers ("Bose SoundLink …", soundbars, home speakers) speak BMAP too and are left out of the name rule. Plain SPP is never evidence, and the device must be an audio device, as for every brand other than Sony.
- Timing: BoseBar throws away what the headset sends in the first 500 ms after the channel opens, so the handshake waits 500 ms and drops anything earlier. One request in flight, 1 s reply timeout, 2 retries (the open clients wait 1–3 s). No source documents battery pushes, so the battery is re-read every 60 s, which also keeps the channel busy.

### Framing

```
<function block> <function> <flags> <length> <payload>
```

- Verified: based-connect's frames (`01 06 02 01 03` sets the QC35's noise level), bose-rfcomm's RFCOMM-level captures and bosectl's conformance cases all have this layout. The length is one byte. There is **no start byte, checksum or escaping** (RFCOMM provides integrity), and no sequence number: a reply is the frame at the request's address with a reply operator.
- The low nibble of `flags` is the operator, the vendor's enum: `00` Set, `01` Get, `02` SetGet (write and return the new value), `03` Status, `04` Error (payload byte 0 = reason), `05` Start, `06` Result, `07` Processing. bose-rfcomm corrected the earlier reading of `06` and `07`. bosectl reads bits 4–5 as a port (non-zero only after a routing setup) and bits 6–7 as a device id.
- A Set or Status from the headset that answers nothing is an update (a mode change from the button).
- Listings (`Start`) answer Processing, then one Status per record, then Result. A switch answers Result on the QC Ultra and Processing (then a Status) on the QuietComfort Headphones.
- Refusals: `01` length, `03` block not supported, `04` function not supported, `05` operator not supported, `06` invalid data, `07` data unavailable, `08` runtime (also: index past the end of a table), `0a` invalid state, `0c` busy. Refusal `18` (not in the vendor's table) locks the QC Ultra generation's diagnostic blocks behind a challenge signed by Bose's servers; nothing a user changes is behind it.
- The parser has no marker to sync on, so it recognises a frame by its header: a function block ≤ `1F` (the highest in the vendor's table), port 0 and a defined operator. Bytes that can't start a frame are skipped; garbage that happens to look like a header is read as one. In practice the channel carries only BMAP.

### Commands the core uses

| Function | Request | Reply | Models |
|---|---|---|---|
| Session opener (BMAP version) | `00 01 01 00` | `00 01 03 05 "1.0.4"` | All (some answer nothing before it) |
| Product id and variant | `00 03 01 00` | `00 03 03 03 <id u16 BE> <variant>`, e.g. `40 0C 01` | All |
| Firmware | `00 05 01 00` | ASCII, e.g. `4.0.4-4360+de6a887` | All |
| Battery | `02 02 01 00` | QC35: `<percent>`. Others: `<percent> ff ff <index>` per cell (`00 00` in the middle on some). Index `00` = the whole headset | All |
| Noise levels (QC35) | `01 06 01 00`; set `01 06 02 01 <level>` | `<level> <mask>`: `00` off, `01` high, `03` low; mask `0B` = the accepted levels. `02` (wind) is refused on bose-rfcomm's QC35 and not offered | QC35, QC35 II |
| Noise scale (NC 700) | `01 05 01 00`; set `01 05 02 02 <step> 01` | `0B <step> <flags>`: 11 steps, step 0 cancels most. The Bose app shows `10 − step` | NC 700 |
| Notifications | `09 02 02 05 01 00 05 02 37` (the Bose app's payload) | Status | NC 700: it answers no write without it |
| Audio modes | List `1F 01 05 00`; current `1F 03 01 00`; switch `1F 03 05 02 <index> 00` (00 = no spoken prompt) | Records `1F 06 03 …`: `<index> <prompt u16> <configurable> <configured> <favorite> <name 32>…` (44, 47 or 48 bytes) | QC45 and newer |
| EQ | `01 07 01 00`; set `01 07 02 02 <value, signed> <band>`, one band per write | `(<min> <max> <value> <band>)×3`, −10…+10, bands 0 bass, 1 mid, 2 treble | QC45, QuietComfort Headphones, QC Ultra Headphones (both) |
| Auto-off | `01 04 01 00`; set `01 04 02 01 <minutes>` | `<minutes>`: 0 never, 5, 20, 40, 60, 180 | QC35 family |
| Voice prompts | `01 03 01 00`; set `01 03 02 01 <flags>` | `<flags> …`: bit 5 on, bits 0–4 language | QC35 family |

Handshake: the opener, the product id, notifications where the model needs them, then queued changes, then the status reads (battery, the model's noise register or mode listing, EQ, QC35 settings, firmware). A write's reply is its read-back (SetGet returns the new value); a refused write is followed by a read. A mode switch is followed by a read of the current mode.

How the modes map: modes 0 and 1 are Quiet and Aware on every model that has modes (their records carry prompt ids `01` and `02`), shown as the Noise Cancelling and Transparency pills. The mode listing also fills the Listening Mode picker with every stored mode, user modes included (an empty slot has prompt 0 and an empty or "None" name). A user's mode leaves the pills unselected. The NC 700's scale doesn't map onto `HeadsetNoiseLevel`, so it is a 0–10 "Noise Cancelling" slider (an extra), as the Bose app shows it, and the NC 700 has no pills. The EQ bands are three sliders (extras), since Bose has no presets.

### Model differences

Keyed by the product id from `00 03`, which bose-rfcomm and bosectl both read from the vendor's product table (it is also the Bluetooth Device ID's product id). A model that isn't in the table gets its firmware and, when it reports one cell, its battery; no noise control, EQ or extras.

| Product id | Model | Noise | EQ | Battery | Evidence |
|---|---|---|---|---|---|
| `400C` | QuietComfort 35 | Levels: off, high, low | — | Single | based-connect, bose-rfcomm (every level written and read back), bosectl |
| `4020` | QuietComfort 35 II | Levels | — | Single | based-connect lists it with noise cancelling; bosectl on hardware |
| `4024` | Noise Cancelling Headphones 700 | 0–10 slider | Read only in the sources; not offered | Single | bosectl on hardware (scale write, notifications) |
| `4039` | QuietComfort 45 | Quiet, Aware, user modes | Yes | Single (`00`) | bosectl on macOS: reads, mode listing, switching |
| `4075` | QuietComfort Headphones (2023) | Quiet, Aware, user modes | Yes | Single | BoseBar and bosectl on hardware |
| `4066` | QC Ultra Headphones | Quiet, Aware, user modes | Yes | Single (`00`) | bose-rfcomm: switching across four modes, EQ write |
| `4082` | QC Ultra Headphones (2nd Gen) | Quiet, Aware, Immersion, Cinema, user modes | Yes | Single (`00`) | bosectl on hardware |
| `4062` | QC Ultra Earbuds (2nd Gen) | As above | Not confirmed; not offered | `01` right, `02` left, `03` case (`04` both buds, not shown) | bosectl on hardware |
| `4064` | QC Earbuds II | Quiet, Aware | Not confirmed | Cells not named: not shown | bose-rfcomm (mode records; index `04` named the case once, never read) |
| `402F` | QC Earbuds (1st gen) | Quiet, Aware | Not confirmed | Cells not named | bosectl (switching works; the mode write doesn't) |

No `HeadsetDriver` capability fields were added: the brand case `.bose`, the vendor UUID in `knownServiceUUIDs` and two detection rules are the only changes to `Brands/Common`.

### Candidates and what's not covered

- **Models:** QC Ultra Earbuds 1st gen (`4072`), Ultra Open Earbuds (`4068`, bosectl config without noise control), QuietComfort Headphones 2nd Gen (`4083`, codename unconfirmed, the QC Ultra 2 layout), Sport Earbuds (`402D`, no ANC; two cells whose sides aren't named), SoundSport Free (`4018`), QuietControl 30 (`4014`; based-connect lists it with noise cancelling), Sport Open Earbuds, Frames. Add each with a capture of `00 03`, `02 02` and the noise register.
- **Wear / on-head:** `02 09` (InEar) and `01 10` (on-head detection, a setting) are named by the vendor but not decoded in any source; `wear` stays nil.
- The QC Ultra generation's live CNC level and spatial audio (`1F 0A`), editing user modes (`1F 06` writes; the read and write layouts differ), wind block, auto-CNC, buttons (`01 09`), multipoint (`01 0A`), sidetone (`01 0B`), auto play/pause (`01 18`), the paired-device list (`04 04`, `04 05`), volume and now playing (`05 05`, `05 06`), the NC 700's CNC presets (`01 0F`), the QC35's wind level, voice prompts and auto-off on newer models (their records differ from the QC35's), and charging state (not in the battery record).
- Anything behind refusal `18`, and BLE (the `FEBE` GATT service).

## 1f. Research: Xiaomi and Redmi

Xiaomi's and Redmi's earbuds of the last few years speak one RFCOMM protocol, the one Xiaomi's earphone app uses (a derivative of JieLi's RCSP, which the vendor SDK is built on). Sources give exact bytes for four models, so there is a driver: `OpenSoundLink/Brands/Xiaomi/`, wired into the app like the others.

### Sources

All checked on 2026-12-17 from GitHub (Codeberg and gadgetbridge.org were not reachable from the research machine, so Gadgetbridge's newer `redmibuds` package and wiki were not read).

| Letter | Source | Licence | What it gives |
|---|---|---|---|
| G | [Gadgetbridge](https://github.com/Freeyourgadget/Gadgetbridge) `service/devices/redmibuds5pro/`, `devices/xiaomi/redmibuds5pro/`, the `redmi_buds_5_pro` settings XML and arrays (GitHub mirror, snapshot of 2024-12-22) | AGPL-3.0, documentation only | A working driver for the **Redmi Buds 5 Pro**: framing, the authentication, opcodes, battery, noise modes with ANC and transparency levels, EQ presets, adaptive ANC, adaptive sound, auto-answer, dual connection, in-ear detection, gestures, custom EQ |
| C | [redmi-buds-linux](https://github.com/creeperkafasi/redmi-buds-linux) `PROTOCOL.md`, `src/auth.rs`, `src/settings.rs`, `tests/vectors.txt` (commit of 2026-11-02) | MIT | From the earphone app (1.38.0i) and an HCI capture of the official app with a **Redmi Buds 6 Play** and a **6 Lite**: framing, flags, status codes, the authentication recovered from the vendor library (3 recorded challenge/response pairs and 1000 vectors), the attribute and config lists, battery, the noise-mode write, EQ ids per model from Xiaomi's product catalogue, and which writes the firmware stores but ignores |
| K | [redmibuds-app](https://github.com/clsasa1/redmibuds-app) `docs/PROTOCOL.md` (commit of 2026-10-23) | AGPL-3.0, documentation only | Three HCI captures of the vendor app with a **Redmi Buds 8 Pro** (firmware 1.2.3.6 and 1.2.3.7), with verbatim frames: RFCOMM channel 28 on `FD2D`, the whole handshake both ways (2 recorded challenge/response pairs), device and run info, every noise, EQ and switch write the vendor app made, and the notifications |

Also read, not relied on: [omipods](https://github.com/felipeoliboni/omipods) (AGPL-3.0; a Redmi Buds 6 Lite owner's port of G, battery and the noise switch, but its notes say the noise bytes looked swapped on that unit); [XiaomayEarbudsWin](https://github.com/Apechi/XiaomayEarbudsWin) `docs/PROTOCOL.md` (MIT; a summary of Gadgetbridge's newer `redmibuds` package, whose per-model feature table is marked "to be confirmed"); T0F1Q2007's Redmi Buds 8 Pro notes (no licence; names the 8 Pro's ANC levels differently from K); xearbudsd's notes (no licence; Xiaomi Buds 3, from the app's code); and xiaomi-earbuds (MIT), whose opcode table doesn't match any capture.

No code was copied: the driver is written from the byte layouts. Every frame K quotes that the driver sends is a unit test, byte for byte. The authentication is checked against the 5 challenge/response pairs recorded from real buds and against C's vectors.

### Transport

- **Bluetooth Classic RFCOMM** on the "MIWEAR" service, UUID `0000FD2D-0000-1000-8000-00805F9B34FB` (`0xFD2D` is Xiaomi's SIG-assigned 16-bit UUID) (G C K). Its channel differs by model (6 on the 6 Play, 29 on the 6 Lite, 28 on the 8 Pro: C K), so the transport finds it through SDP. The buds also offer plain SPP channels, which are not the control channel (C).
- The vendor app does not use BLE for these settings (K saw no ATT traffic). BLE GATT `FD2D` / `AF00` exists for Fast Pair–style pop-ups and BLE-only buds.
- The buds serve the control channel only to a host they are connected to; with the phone app open, it may be busy (C).
- **Detection:** the `FD2D` service in the cached SDP records, else a name containing "Redmi Buds" or "Xiaomi Buds", for an audio device. Plain SPP is never evidence. Both rules come after every other brand's (Sony first), so no device that matched before matches differently now.

### Framing

```
FE DC BA <type> <opcode> <len u16 BE> [<status>] <seq> <payload> EF
```

- No checksum, no escaping. `len` counts status, seq and payload (G C K). Several frames can arrive in one read (G); the parser waits for whole frames and resyncs on a bad length or trailer.
- `type`: bit 7 = a command (no status byte), bit 6 = expects a response, bits 0–2 = an app id (C). Seen: `C4` our request (app 4, as G and the vendor app in K send), `C0` the buds' request, `C7` the buds' notification, `04` a response (G K). G tells responses apart by bit 6, C by bit 7; they agree on every type seen.
- `seq`: each side counts its own requests; a response repeats the request's (K). The vendor app starts anywhere (K).
- `status`: 0 ok, 1 failed, 2 unknown command, 3 busy, 4 no resource, 7 parameter error, 9 not supported (C).
- Every notification (`C7`) is acknowledged with an empty response: same opcode and sequence, `04 <op> 00 02 00 <seq>` (G K).

### Authentication

Both sides challenge each other once per connection (G C K; K shows the whole exchange):

```
→ C4 50  01 <challenge 16>         ← 04 50  00 <seq> 01 <F(challenge) 16>
→ C4 51  01 00                     ← 04 51  00 <seq> 01
← C0 50  01 <challenge 16>         → 04 50  00 <seq> 01 <F(challenge) 16>
← C0 51  01 00                     → 04 51  00 <seq> 01
```

`F` has no secret: it is the Bluetooth SAFER+ round function (E1 / Ar′ style, 8 rounds, 128-bit key) keyed with the challenge (last byte XOR 6) and encrypting the constant `11 22 33 33 22 11 11 22 33 33 22 11 11 22 33 33` (G, C, which found the same function in the vendor library). G doesn't check the buds' answer; the driver checks it and only logs a mismatch. If the buds don't challenge back (C says they may not), the handshake completes 1.5 s after our confirmation is answered.

### Commands the driver uses

| Function | Phone → buds | Buds → phone | Sources |
|---|---|---|---|
| Device info | `02 FF FF FF FF` | attributes `<len> <type> <value>`: `01` firmware (2 × u16, nibbles: `12 36` = 1.2.3.6), `03` VID/PID (`2717` = Xiaomi), `07` left, right, case | G C K |
| Run info | `09 FF FF FF FF` | attributes: `09` noise mode, `0A` in-ear detection (00 = on) | G K |
| Noise mode | `08 02 04 <00 off, 01 noise cancelling, 02 transparency>` | response; `C7 0E 02 04 <mode>` on changes | G C K |
| Noise level | `F2 04 00 0B <mode> <level>` | `C7 F4 04 00 0B <mode> <level>` | G C K |
| In-ear detection | `08 02 06 <00 on, 01 off>` | run info `0A` | G K |
| Read settings | `F3 <id u16>…` | configs `<len> <id u16> <value>` (and a long form `FF <id u16> <len u16> <value>`) | G C K |
| Write a setting | `F2 <len> <id u16> <value>` | response, often `C7 F4` with the value | G C K |
| Batteries | — | `C7 0E 04 00 <L> <R> <case>` | G K |

Batteries: level `& 7F`, bit 7 = charging, `FF` = not known (the case reports `FF` once the buds are out of it: C). Config ids: `03` auto-answer, `04` dual connection, `07` EQ preset, `0B` noise level, `25` adaptive ANC, `29` adaptive sound (G K). The noise mode must be written with `08`: writing config `0B` alone is stored and reported back but doesn't switch the sound (C), and the firmware resets the level on a mode change (C), so a level is written after the mode.

After the handshake the driver reads device info, run info and the model's settings, then sends queued changes. One request is in flight at a time, resent after 1 s at most twice. Writes are read back, because the firmware answers `ok` to writes it then ignores (C). A noise report that arrives while a noise change is on its way is held back, as in the other drivers. The batteries are re-read every 5 minutes, which also keeps the channel from idling; the buds push changes anyway.

### Model differences

The buds don't describe what they have: the vendor app gets each model's features from Xiaomi's servers, and the firmware accepts writes to settings it doesn't have (C). So the controls come from a table (`XiaomiModelCatalog`), keyed by the PID the buds report where a source gives it, else by the longest model name the Bluetooth name contains. A model not in the table gets battery and firmware only.

| Model | PID | Noise control | Levels | EQ presets (ids) | Switches | Evidence |
|---|---|---|---|---|---|---|
| Redmi Buds 5 Pro | not in a source | off, noise cancelling, transparency | ANC: Balanced 0 → medium, Light 1, Deep 2; transparency style: Regular 0, Enhance Voices 1, Enhance Ambient Sounds 2 | Standard 0, Enhance Treble 6, Enhance Bass 5, Enhance Voice 1 | adaptive ANC, adaptive sound, auto-answer, dual connection, in-ear detection | G |
| Redmi Buds 8 Pro | `50E3` | off, noise cancelling, transparency | — | Standard 0, Enhance Voice 1, Enhance Bass 5, Enhance Treble 6 | adaptive sound, auto-answer, dual connection, in-ear detection | K (every write captured) |
| Redmi Buds 6 Play | `509B` | none | — | Balanced 0, Enhance Treble 6, Enhance Bass 5, Enhance Voice 1, Boost Volume 7 | — | C (tested by ear) |
| Redmi Buds 6 Active | not in a source | none | — | as the 6 Play | — | C (Xiaomi's catalogue) |

- Id 10 is the custom curve on the 5 Pro and 8 Pro; it shows as "Custom".
- The 8 Pro's levels are left out: K's capture has a depth slider of `00`–`13`, and T0F1Q2007's notes name four depths `00`–`03` differently. Its transparency levels are named in opposite orders by the two.
- **Wearing status** is left out on every model: config `0C` carries in-ear and in-case bits (G, K), but G and K lay the bits out differently and neither is sure. Needs a capture with the buds taken out one at a time.

**Candidates** (same protocol, but not enough per-model evidence):

- Redmi Buds 6 Lite: C confirms battery and the noise-mode write (and a 0–2 level without names), but omipods reports transparency and noise cancelling swapped on its unit. Battery only until a capture settles it.
- Redmi Buds 6, 6 Pro, Xiaomi Buds 5 and later, Redmi Buds 8 / 8 Active / 8 Lite: Gadgetbridge's newer `redmibuds` package covers several of them, but it couldn't be read from here; XiaomayEarbudsWin's table of them is unconfirmed. Battery only.
- Redmi Buds 3 Pro, 4 Active, 8 Active: omipods says Gadgetbridge drives them with a different internal protocol. If they don't answer the handshake, the app says so and shows nothing else.

### Not in this driver

Gestures (`02`, `0A`) and the long-press noise cycle, custom EQ (`37`), find my earbuds (`09`), the time sync (`28`), low latency (`2F`), spatial audio, the fit test, firmware update and serial number. Gestures, the noise cycle, find and the time sync are in K's captures and G, and could be added the same way: a payload, a decoder, a test and a session intent.

`HeadsetDriver.swift` gained only the `.xiaomi` brand case, `FD2D` in `knownServiceUUIDs` and the two detection rules. Extras are `xiaomi.*` settings: the transparency style (Sound), adaptive ANC and adaptive sound (Sound), auto-answer (Voice), dual connection (My Device), in-ear detection (Controls).

---

## 1g. Research: Huawei and Honor

Huawei's FreeBuds, FreeClip and FreeLace and Honor's Earbuds speak one protocol over Bluetooth Classic RFCOMM: TLV parameters in a small frame with a CRC. Models differ in which commands they answer, not in the layout, so the driver is one session with a per-model list of features.

### Sources

| Source | Licence | What it gives |
|---|---|---|
| [OpenFreebuds](https://github.com/melianmiko/OpenFreebuds) (MelianMiko and contributors, checked 2026-12-17 at `0829d9f`) | GPL-3.0 | Everything the driver uses: framing and CRC (`driver/huawei/package.py`, `utils.py`), the receive loop (`driver/huawei/driver/generic.py`), one handler per feature (`driver/huawei/handler/`), one handler list per model (`driver/huawei/driver/per_model/`), the name table (`driver/constants.py`), the macOS SPP lookup (`openfreebuds_backend/darwin/_sdp.py`, checked on a FreeBuds Pro 4), and device dumps in its tests (`driver/huawei/test/`) |
| Gadgetbridge (Huawei earbuds) | AGPL-3.0 | Read as documentation only; no code or table taken. Its home, codeberg.org, is not reachable from the build sandbox |

The driver in `OpenSoundLink/Brands/Huawei/` is ported from OpenFreebuds, which is GPL-3.0 like this app; each file header names the OpenFreebuds files and functions it follows. The tests replay the device dumps from OpenFreebuds' test suite byte for byte (`HuaweiDumps` in `Tests/HeadsetCoreTests/HuaweiTestSupport.swift`).

### Transport

- **Bluetooth Classic RFCOMM, the Serial Port Profile service.** OpenFreebuds' macOS backend picks the SDP record whose class list has SPP (`0x1101`) first and falls back to a fixed channel per model (1 on most, 16 on the 4i, 5i, SE and FreeLace Pro). `RFCOMMTransport` gets `[SPP]`, so it opens the channel the cached SPP record names, or runs an SDP query first.
- Huawei lists no vendor service, so detection goes by name: "HUAWEI FreeBuds …", "HUAWEI FreeClip …", "HUAWEI FreeLace …", "FreeBuds …", "HONOR Earbuds …" and "荣耀Earbuds …", only for an audio device (Bluetooth major class Audio/Video), after every other brand's rules. Plain SPP is never evidence. Huawei phones, watches and laptops don't match.
- Timing: OpenFreebuds talks as soon as the socket opens; the driver waits 350 ms as for other brands, and 2 s on the FreeLace Pro (`_spp_connect_delay = 2`, "cooldown to prevent device hang"; OpenFreebuds waits before connecting, the driver after the channel opens). One request in flight, 2 s reply timeout (OpenFreebuds allows 3 s per handler attempt), one retry. The buds push battery changes (`01 27`), but the battery is still re-read every 60 s, which also keeps the channel busy.
- The first request is the battery read: every model has it. If it goes unanswered and nothing arrived on the channel, the driver reports a silent link and the transport gives up on that channel (there is no second service to try).

### Framing

```
5A <length u16 BE> 00 <service> <command> {<type> <len> <value>}… <crc u16 BE>
```

- `length` counts the `00`, the two command bytes and the parameters. The CRC is CRC-16/XMODEM (polynomial `1021`, init 0) over everything before it, from the `5A` on. No escaping, no sequence numbers. Verified against every dump in OpenFreebuds' tests (the only literal that fails, `5a0006002b6c020101fd` in `test_low_latency.py`, is a truncated test string and isn't a frame).
- A read request lists the parameter types it wants, with empty values (`01 08 01 00 02 00 03 00`). A reply carries the request's command id; OpenFreebuds matches them that way, one waiter per id, and so does the driver. Frames nobody asked for are updates.
- Values are one byte where the handlers read one; gesture codes are signed (`FF` = off).
- OpenFreebuds' parser doesn't check the CRC; the driver does and drops a bad frame (resyncing one byte later), as for Samsung. Its receive loop reads one byte too few per frame (`length` instead of `length + 1` after the 4-byte header); the driver uses the frame's real size.

### Commands the driver uses

| Function | Request | Reply / notes | Source |
|---|---|---|---|
| Battery | `01 08`, types 1 2 3: `5A 00 09 00 01 08 01 00 02 00 03 00 FB B9` | 1 overall, 2 `<left> <right> <case>`, 3 charging flags (any `01` = charging). Push `01 27`, same layout | `battery.py`, `test_battery.py` dumps |
| Device info | `01 07`, types 0…31 | 3 hardware, 7 software (the firmware shown), 9 serial, 10 sub-model, 15 model id (logged) | `info.py` |
| Noise control | read `2B 2A` types 1 2; write `2B 04 01 02 <mode> FF` (mode) or `2B 04 01 02 <active mode> <level>` (level), then read again | type 1 = `<level> <mode>`. Modes 0 off, 1 cancellation, 2 awareness. Cancellation levels 0 normal, 1 comfort, 2 ultra, 3 dynamic (`w_cancel_dynamic`); awareness 1 voice boost, 2 normal (`w_voice_boost`) | `anc.py` |
| Noise change (FreeLace Pro) | — | `2B 03` type 1 = 0…2: read `2B 2A` again | `anc.py` `OfbHuaweiAncLegacyChangeHandler` |
| Wearing | — | `2B 25` types 1 and 2 (one per earbud); `2B 03` type 8 or 9 (1 = in ear) | `state_in_ear.py`, `test_state_in_ear.py` |
| EQ preset | read `2B 4A` types 1…8; write `2B 49 01 01 <id>`, then read again | 2 current (signed), 3 the built-in presets the buds list, 8 custom presets (36-byte records) | `config_equalizer.py` |
| Low latency | read `2B 6C` type 2; write `2B 6C 01 01 <0/1>`, read back after 1 s | 2 = `01` on; a write is answered `7F 04 00 01 86 A0` | `low_latency.py`, `test_low_latency.py` dumps |
| Auto-pause | read `2B 11` type 1; write `2B 10 01 01 <0/1>` | 1 = `01` on; write answered `7F 04 00 01 86 A0` | `config_auto_pause.py`, `test_config.py` dumps |
| Sound quality preference | read `2B A3` type 1; write `2B A2 01 01 <0 connection / 1 quality>`, then read | type 2 | `sound_quality_preference.py`, `test_buds7.py` dumps |
| Dual connect (on/off only) | read `2B 2F` type 1; write `2B 2E 01 01 <0/1>`, then read | type 1 | `dual_connect/handler.py` |
| Double / triple tap | read `01 20` / `01 26` types 1 2; write `01 1F` / `01 25` with type 1 (left), 2 (right) or 4 (during calls) = code | 1 left, 2 right, 3 the codes the buds offer, 4 during calls. Codes −1 off, 0 voice assistant, 1 play/pause, 2 next, 7 previous; during calls −1 off, 0 answer. FreeBuds 3: 0 assistant, 1 play/pause, 3 switch noise control, 4 next | `abstract/multi_tap.py`, `buds_3.py`, `test_gestures.py` and `test_buds3.py` dumps |
| Touch and hold | read `2B 17` types 1 2; write `2B 16` type 1, 2 or 4 = code, sent without waiting | −1 off, 10 switch noise control; with `w_extra_options` also 0 assistant, 18 volume up, 19 volume down; during calls −1 off, 0 answer | `action_long_tap_split.py`, `test_gestures.py` dumps |
| Touch and hold cycle | read `2B 19` types 1 2; write `2B 18` type 1 or 2 = code, without waiting | 1 off/NC, 2 off/NC/awareness, 3 NC/awareness, 4 off/awareness | as above |
| Swipe | read `2B 1F` types 1 2; write `2B 1E 01 01 <c> 02 01 <c>` | −1 off, 0 adjust volume | `action_swipe_gesture.py`, `test_gestures.py` dumps |
| FreeLace Pro long tap | read `2B 17`; write `2B 16 01 01 <c> 02 01 <c>` | −1 off, 3 off/NC, 5 off/NC/awareness, 6 NC/awareness | `action_long_tap.py` |
| FreeLace Pro power button | read `01 20`; write `01 1F 01 01 <c> 02 01 <c>` | −1 off, 12 switch device | `action_power_button.py` |
| Logs | — | `0A 0D`, ignored | `logs.py` |

Two places where the driver follows what OpenFreebuds sends, not what its code seems to mean:

- **Noise mode writes end in `FF`.** `anc.py` means to send `00` after "off", but compares a `bytes` value with the int 0, which is never true, so every mode change it has sent to real buds is `<mode> FF`. The driver sends the same.
- **The in-call touch-and-hold value is read from type 4.** `action_long_tap_split.py` checks type 4 and then reads type 2's value; the write uses type 4. The driver reads type 4.

How it maps: the three modes are the Noise Cancelling, Transparency and Off pills. Cancellation levels map comfort → Light, normal → Medium, ultra → Deep, dynamic → Auto, offered in OpenFreebuds' order. A level chosen while another mode is on sends the mode first, then the level (the source only sends a level for the active mode). Voice boost is a switch on the Sound page, shown while Awareness is on. The settings are extras: Audio Priority (sound quality), Low Latency and Voice Boost on Sound; Pause When Removed and the gestures (`.choice`) on Controls; Dual-Device Connection on My Device. A gesture offers the codes the source names, filtered by the codes the buds list for double and triple tap; a current code the source doesn't name shows as "Other (n)". A setting appears only once the buds answered its read.

### Model differences

Keyed by the Bluetooth name, as OpenFreebuds does: the buds report a model id in `01 07` (for example `BTFT0027`), but no source maps ids to feature sets. Each entry has exactly the handlers of its OpenFreebuds driver class. A name that isn't in the table (renamed buds, a newer model) gets battery and firmware only.

| Names | Driver class (`per_model/`) | Noise | EQ presets | Gestures | Other |
|---|---|---|---|---|---|
| HUAWEI FreeBuds 3, FreeBuds 3 | `buds_3.py` | — | — | Double tap (own table) | Wearing |
| HUAWEI FreeBuds 4i, HONOR Earbuds 2 / 2 SE / 2 Lite | `buds_4i.py` | Modes, no levels | — | Double tap, hold (left) + cycle | Wearing, auto-pause |
| HUAWEI FreeBuds 5i | `buds_5i.py` | Levels + dynamic | 1 Default, 2 Bass, 3 Treble, 9 Vocals | Double (in call), triple, hold (both) + cycle, swipe | Wearing, auto-pause, quality, low latency, dual connect |
| HUAWEI FreeBuds 6i | `buds_6i.py` | Levels + dynamic | as 5i | as 5i | as 5i |
| HUAWEI FreeBuds 7 | `buds_7.py` | Levels + dynamic | 5 Default, 9 Vocals, 2 Bass, C9 Symphony (the captured frame), 13 Movie, 15 Podcast, 14 Game, 16 Sport | Double (in call, both buds at once, not waited for), triple (not waited for), hold + cycle, swipe | as 5i |
| HUAWEI FreeBuds Pro | `buds_pro.py` | Levels + dynamic + voice boost | — | Hold (both) + cycle, swipe | Wearing, dual connect |
| HUAWEI FreeBuds Pro 2 | `buds_pro_2.py` | Levels | 1, 2, 3 | Hold (both) + cycle, swipe | Wearing, auto-pause, quality, dual connect |
| HUAWEI FreeBuds Pro 3, Pro 4, FreeClip | `buds_pro_3.py` | Levels + dynamic + voice boost | 5 Default, 1 Bass, 2 Treble, 9 Vocals | Double, hold (both) + cycle, swipe | Wearing, auto-pause, quality, low latency, dual connect |
| HUAWEI FreeBuds Pro 5 | `buds_pro_5.py` | as Pro 3 | as Pro 3 | as Pro 3 | as Pro 3 |
| HUAWEI FreeClip 2 | `free_clip_2.py` | — | 1, 2, 3, 9 | Double, triple, hold (left, extra actions) + cycle, swipe | Wearing, auto-pause, quality, low latency, dual connect |
| HUAWEI FreeBuds SE | `buds_se.py` | — | — | Double tap | — |
| HUAWEI FreeBuds SE 2 | `buds_se_2.py` | — | 1, 2, 3, 9 | Double (in call), triple, hold in call only | Low latency |
| HUAWEI FreeBuds SE 4 ANC | `buds_se_4.py` | Levels + dynamic | 1, 2, 3, 9 | Double (in call), triple, hold (both, extra actions) + cycle | Low latency |
| HUAWEI FreeBuds Studio (over-ear) | `buds_studio.py` | Levels + dynamic + voice boost | 1, 2, 3, write-only | — | One battery, auto-pause |
| HONOR Earbuds S2, 荣耀Earbuds S2 | `honor_earbuds_s2.py` | Levels | — | — | Wearing |
| HUAWEI FreeLace Pro (neckband) | `lace_pro.py` | Levels; button changes re-read | — | Long tap, power button | 2 s settle |
| HUAWEI FreeLace Pro 2 (neckband) | `lace_pro_2.py` | Levels + dynamic + voice boost | The buds' own list | Hold (left) + cycle | One battery, quality, low latency, dual connect |

Notes on the table:

- The FreeBuds Pro 3 driver lists two EQ handlers: one with presets 5/1/2/9 and one (`w_custom`) that would name the buds' own list with `KNOWN_BUILT_IN_PRESETS` (1 Default, 2 Bass, 3 Treble, 9 Vocals). They disagree on ids 1 and 2; the driver uses the first, model-specific list. Pro 5, Pro 4 and the FreeClip share it. Check on hardware.
- The FreeClip is mapped to the Pro 3 driver upstream, though it is open-ear. Its noise control appears only if it answers `2B 2A`.
- Presets from the buds' own list (FreeLace Pro 2) are named from `KNOWN_BUILT_IN_PRESETS`; other ids show as "Preset n".
- The FreeBuds Studio can't read its preset (`wo_read`): the picker offers the presets with none selected until one is chosen.

### Not in this driver

- **Charging per part.** Type 3 of the battery reply has one flag per part (the dump has 3), but OpenFreebuds only reads "any flag set", so which flag is which part isn't known. Charging is shown only on one-battery models (Studio, FreeLace Pro 2). Needs a capture with one bud charging.
- **Which wearing flag is which earbud.** `2B 25` types 1 and 2 aren't named. The driver shows "In Both Ears" and "Not in Ears" when they agree and nothing when they differ; `2B 03`'s single flag shows "In Both Ears" when set and nothing otherwise. Needs a capture with one bud out.
- **Custom EQ presets** (type 8 records, creating, editing and deleting them with `2B 49` types 1–5) and the band editor. A custom preset in use shows as "Custom".
- **Pinch gestures** (FreeBuds 7, `2B 92`): write-only, no state to read, so no control can show the current setting.
- **Dual connect's device list** (`2B 31` enumeration, `2B 32` preferred device, `2B 33` connect / disconnect / unpair, `2B 36` change event): only the on/off switch is driven.
- **Voice prompt language** (`0C 01` / `0C 02`): OpenFreebuds can't read the current language.
- **FreeLace Pro long-tap code 9** ("noise_control_off_an" in `action_long_tap.py`): the name is unclear, so it isn't offered; the buds' current value still shows as "Other (9)".
- Models OpenFreebuds doesn't list (FreeBuds 4, 5, 6, Lipstick, other Honor models): battery and firmware only until someone maps them.

---

## 2. Research: the other brands

Survey of open-source work, checked by cloning each project and reading its licence file. Gadgetbridge findings come from the 2024-12 GitHub mirror.

| Brand | Best open source (licence) | Transport | Framing | Documented features | macOS |
|---|---|---|---|---|---|
| **Samsung Galaxy Buds** (core done, [1d](#1d-research-samsung-galaxy-buds)) | [GalaxyBudsClient](https://github.com/timschneeb/GalaxyBudsClient) (GPL-3.0); Gadgetbridge (AGPL-3.0); BudsLink (GPL-3.0); QuickBuds `SAMSUNG-PROTOCOL.md` (GPL-3.0, untested on hardware) | RFCOMM. Buds 2019: `00001102-0000-1000-8000-00805F9B34FD`; Buds+ / Live / Pro: SPP; Buds2 Pro: `2E73A4AD-332D-41FC-90E2-16BEF06523F2` (sources disagree) | 2019: `FE type size id payload crc16 EE`; later: `FD size16 id payload crc16 DD`; CRC-16/XMODEM | L/R/case battery, ANC / ambient / adaptive, EQ presets, touch lock, find | IOBluetooth RFCOMM. Easy |
| **Nothing / CMF** | Gadgetbridge (Ear 1/2/stick, CMF Buds Pro 2); BudsLink (22 models, GPL-3.0); something-x, nada (MIT); EarA-linux (GPL-3.0); ear (web) (AGPL-3.0) | RFCOMM `AEAC4A03-DFF5-498F-843A-34487CF133EB` | `55 control16 cmd16 len16 fsn payload [crc16]`, all LE; CRC-16/MODBUS when control bit `0x20` is set (verified: [section 1b](#1b-research-nothing-and-cmf)) | Battery, ANC levels / adaptive / transparency, in-ear, EQ | IOBluetooth. Easy; core done |
| **Anker Soundcore** (core done, [1c](#1c-research-anker-soundcore)) | [OpenSCQ30](https://github.com/Oppzippy/OpenSCQ30) (GPL-3.0, ~40 models); Gadgetbridge; BudsLink; QuickBuds `SOUNDCORE-PROTOCOL.md` | RFCOMM on `0CF12D31-FAC3-4553-BD80-D6832E7xxxxx` (suffix = model) or SPP | Host `08 EE 00 00 00`, device `09 FF 00 00 01`, `cmd16 len16 payload sum8`; the length counts the whole frame | Battery, ANC / transparency with levels, custom EQ, buttons | IOBluetooth. Easy; well documented |
| **Huawei / Honor FreeBuds** (driver done, [1g](#1g-research-huawei-and-honor)) | [OpenFreebuds](https://github.com/melianmiko/OpenFreebuds) (GPL-3.0, ~17 models incl. Honor Earbuds S2); Gadgetbridge (FreeBuds 5i) | RFCOMM SPP (fixed channel per model) | `5A len16BE 00 service cmd {TLV} crc16BE` (XMODEM) | Battery, ANC / awareness with levels, EQ, gestures, in-ear, dual connect | IOBluetooth. Medium (per-model drivers) |
| **Xiaomi / Redmi Buds** (core done, [1f](#1f-research-xiaomi-and-redmi)) | Gadgetbridge (Redmi Buds 5 Pro, AGPL-3.0); redmi-buds-linux (MIT); redmibuds-app's 8 Pro captures (AGPL-3.0) | RFCOMM `0000FD2D-…` | `FE DC BA type opcode len16 [status] seq payload EF`; a SAFER+ challenge-response with public constants comes first | Battery, ANC modes and levels, EQ presets, switches | IOBluetooth. Done |
| **Bose** | [bosectl](https://github.com/aaronsb/bosectl) (MIT; already runs on macOS through IOBluetooth); based-connect (GPL-3.0, QC35 era); Gadgetbridge (QC35) | RFCOMM SPP / `00000000-DECA-FADE-DECA-DEAFDECACAFF`, channel 2 or 8 | BMAP `block func operator len payload`, no checksum | Battery, CNC 0–10 and modes, 3-band EQ, buttons, multipoint | IOBluetooth. Easy; proven on macOS |
| **Sennheiser** | momentum4-control (MIT); BudsLink (MTW3/4, Momentum 4/5, Accentum) | RFCOMM `A2129FF3-081B-4C45-8AFE-469D9C4842EC` | Qualcomm GAIA v3 `FF 03 len16 vendor16 cmd16 payload` | ANC, transparency, adaptive, parametric EQ, bass boost | IOBluetooth. Medium (GAIA is shared with other Qualcomm brands) |
| **JBL** | JblTray (MIT, Windows; Tune Flex 2 only) | **BLE GATT** service `65786365-6C70-6F69-6E74-2E636F6D0000` (`…0002` write, `…0001` notify) | `AA cmd len payload` | Battery, ANC / Ambient / TalkThru, ANC level, find | CoreBluetooth. Hard: one model verified, and macOS hides BLE addresses, so the BLE side is matched to the Classic device by name |
| **Jabra** | JabraLibre (Android) is reported GPL-3.0, but no source could be reached | RFCOMM (reported) | Not found | — | Not feasible from public sources today |
| **Marshall** | None found | — | — | — | Not feasible from public sources today |
| **AirPods** | Handled by macOS | — | — | — | Out of scope |

Licences: GPL-3.0 code can be reused with its notices kept. MIT and Apache code can be reused with attribution. Gadgetbridge is AGPL-3.0: GPL-3.0 §13 allows combining with it, but a copied file stays AGPL. Our policy is to copy no code. We re-implement from the documented byte layouts, which are facts, and credit each source in the driver's header and in the README.

### Brand order

1. OPPO / OnePlus / realme: core done (phase 1).
2. Soundcore and Nothing / CMF: RFCOMM, well documented, GPL/MIT sources, many models. Nothing / CMF: core done (phase 1b); Soundcore: core done (phase 1c).
3. Samsung Galaxy Buds and Bose: RFCOMM, well documented; Bose is already proven on macOS.
4. Huawei / Honor, Sennheiser (GAIA), Xiaomi / Redmi (authentication). Xiaomi / Redmi: core done (1f). Huawei / Honor: driver done (1g).
5. JBL: needs the BLE transport.
6. Jabra and Marshall: wait for public protocol work.

---

## 3. Design

### Layers

```text
 UI (popover, window, HUD, hotkey, scenes)
        │  reads HeadsetState (ObservableObject, main thread), calls its intents
 HeadsetController            ← one per app; owns the active driver; Bluetooth-agnostic
        │  HeadsetDriver protocol
 ┌──────┴───────┬──────────────────┬─────────────┐
 SonyDriver     OPPODeviceSession  SoundcoreDriver …   ← Foundation-only, tested with fakes
        │  HeadsetTransport protocol (bytes in / out, open / close)
 RFCOMMTransport (IOBluetooth)     GATTTransport (CoreBluetooth, later)
        │
 HeadsetDiscovery: connect notifications + SDP + names → HeadsetBrandDetector → driver
```

### Capability model (`Brands/Common/HeadsetDriver.swift`)

`HeadsetSnapshot` is what the UI shows for any brand. **A nil feature is hidden**, the same rule the Sony UI follows today, so no brand shows a control it lacks.

- `batteries: HeadsetBatteries`: `single` for over-ear headsets; `left`, `right`, `chargingCase` for earbuds; each a `HeadsetBattery` (level 0–100, charging).
- `noiseControl: HeadsetNoiseControlState?`: the options this model offers, as `HeadsetNoiseSelection` (mode plus optional level), and the current one. Modes are `off`, `noiseCancelling`, `transparency` and `adaptive`; levels are `light`, `medium`, `deep` and `automatic`. Sony maps to it as Noise Cancelling → `.noiseCancelling`, Ambient Sound → `.transparency`, Off → `.off`. Sony's ambient level 1–20 and Focus on Voice become **extras** (below), not levels, since no other brand has them in that form.
- `equalizer: HeadsetEqualizerState?`: presets as (brand id, name) plus the current id. An id not in the list shows as "Custom". Band editing becomes an optional `HeadsetEqualizerBands` capability in phase 2 (bands, range, values), which Sony and Soundcore have.
- `wear`, `firmwareVersion`, `modelName`, `form` (glyph), connection flags, `lastError`.
- `wear: HeadsetWearState?`: per bud in an ear. Phase 2 adds `onHead` for over-ear headsets, so Sony's `WearingStatus` (worn, left / right out, removed) maps to it. OPPO earbuds report it per bud. Samsung, Nothing, Huawei and Soundcore have the same.
- **Playback** (phase 2): `playback: HeadsetPlaybackState?` (playing / paused / stopped), `volume: HeadsetLevel?` (value and range; Sony 0–30), and `playbackControls: Set<HeadsetPlaybackControl>` (play, pause, next, previous). Sony reports these now. OPPO buds have no playback channel of their own, so they get none and the popover hides the row.
- **Listening modes** (phase 2): a generic `soundStyle: HeadsetChoice?` (options with ids and titles, current, ones unavailable right now, and an error), for Sony's Standard / Background Music / Cinema with its room size, OnePlus spatial audio and game sound type, Samsung's 360 Audio, and Soundcore's spatial modes. It is shown as a picker on the Sound page.
- **Noise-control details that only one brand has** stay extras: Sony's adaptive ambient sound and its sensitivity (a toggle and a choice, shown under Ambient Sound), the NC Optimizer (an *action* extra with a progress phase), and the sound-pressure reading (a read-only *value* extra). The `.adaptive` noise mode is reserved for buds that switch between ANC and transparency themselves (OnePlus Adaptive, AirPods-style); Sony's adaptive ambient is a variant of transparency, not this mode.
- **Extras** (phase 2): brand-specific settings that don't generalise (Sony DSEE, Speak-to-Chat, connection priority; OnePlus game mode, BassWave; Samsung touch lock). These are described generically so the window can render them without per-brand views:

  ```swift
  enum HeadsetSettingValue { case toggle(Bool), choice(id: UInt8, options: [(UInt8, String)]), level(Int, ClosedRange<Int>),
                             action(progress: String?), reading(String) }
  struct HeadsetSetting { let id: String; let title: String; let page: HeadsetSettingsPage; var value: HeadsetSettingValue }
  ```

  The driver lists the ones the headset reported. The UI shows them on the named page (Sound, Voice, Controls) with standard toggles, pickers and sliders, and writes back with `driver.set(settingID:value:)`. Scenes save them by `id`, under the same "only what the headset reports" rule.

### Driver protocol

`HeadsetDriver` (in the tree) has the shape `SonyDeviceSession` already has: transport events in (`transportDidOpen`, `transportDidFailToOpen`, `transportDidClose`, `receive`), state out (`snapshot`, `onSnapshotChange`, `onReady` once per Bluetooth connection, `log`), and intents (`ensureChannelOpen`, `refreshStatus`, `setNoiseControl`, `setEqualizerPreset`). Every driver keeps the behaviour Sony established:

- Changes made while the channel is closed are queued, one per kind with the newest winning, and sent after the next handshake.
- A user action re-opens the channel (`ensureChannelOpen`); an open watchdog clears "Connecting…".
- One request in flight with a timeout and at most 2 retries (OPPO: 1 s, as Sony).
- An optimistic UI update, corrected by the headset's report. A refusal reverts it and explains why (OPPO: "Put an earbud in your ear…").
- `onReady` fires once per baseband connection, when battery and mode are known or a timeout after the handshake, and never again on a silent reopen. This drives the HUD.

### Transport

`HeadsetTransport` is `SonyTransport` renamed: `isOpen`, `write`, `openChannel`. Each driver states its `HeadsetTransportKind`: `.rfcomm(serviceUUIDs:)` in order, or `.gatt(service:write:notify:)`. The RFCOMM adapter (`RFCOMMTransport`) is the former `SonyBluetoothManager` minus everything Sony-specific: one open at a time, the 12 s open timeout plus `isOpen()` polling, `writeAsync` with buffers freed on completion, the hop to main with bytes copied, the reconnect series 1, 2, 4, 8, 15, 30 s while the headset is baseband-connected, and the single-instance rule. All of section 4.6 of CLAUDE.md applies to every RFCOMM brand unchanged. Two things are per brand: the settle delay (Sony 350 ms, OPPO 300 ms) and the refresh interval (Sony 60 s, OPPO 300 s), which come from the driver's `Timing`. A GATT adapter arrives with the first BLE brand (JBL).

### Detection

`HeadsetBrandDetector.detect(HeadsetDeviceInfo)` decides which driver to start for a newly connected device:

1. SDP service UUIDs naming the control service (Sony MDR v2/v1, OPPO `079A`/`1107`, Nothing `AEAC4A03…`, Soundcore `0CF12D31…`, Samsung, Sennheiser, Xiaomi `FD2D`…). Strongest evidence.
2. BLE manufacturer company IDs (OPPO `0x079A`, OnePlus `0x072F`, …).
3. The name ("OnePlus…", "realme…", "WF-…"), for devices whose SDP record isn't cached yet.

Plain SPP is never evidence on its own (Bose runs BMAP on SPP, but is recognised by its vendor UUID or its name; Huawei runs on SPP and has no vendor UUID, so only its names on an audio device count). The detector covers Sony, the OPPO family, Nothing / CMF, Soundcore, Bose, Samsung, Xiaomi / Redmi and Huawei / Honor, in that order; each new driver adds its rule and a test.

### File layout

```text
OpenSoundLink/Brands/
├── Common/   HeadsetDriver.swift (snapshot, capabilities, driver/transport/scheduler protocols, detection)
├── OPPO/     OPPOProtocol.swift (UUIDs, framing, parser), OPPOCommands.swift (payloads, decoders),
│             OPPOModels.swift (per-model bits), OPPODeviceSession.swift (the driver)
├── Nothing/  NothingProtocol.swift (UUID, framing, CRC, parser), NothingCommands.swift (payloads, decoders),
│             NothingModels.swift (per-model modes and presets), NothingDeviceSession.swift (the driver)
├── Soundcore/ SoundcoreProtocol.swift (UUIDs, framing, parser), SoundcoreCommands.swift (payloads, decoders),
│             SoundcoreModels.swift (per-model state layouts), SoundcoreDeviceSession.swift (the driver)
├── Bose/     BoseProtocol.swift, BoseCommands.swift, BoseModels.swift, BoseDeviceSession.swift
├── Samsung/  SamsungProtocol.swift, SamsungCommands.swift, SamsungModels.swift, SamsungDeviceSession.swift
├── Xiaomi/   XiaomiProtocol.swift, XiaomiAuthentication.swift, XiaomiCommands.swift, XiaomiModels.swift,
│             XiaomiDeviceSession.swift
├── Huawei/   HuaweiProtocol.swift, HuaweiCommands.swift, HuaweiModels.swift, HuaweiDeviceSession.swift
└── Sony/     SonyDeviceSession.swift (+HeadsetDriver), SonyHeadsetSnapshot.swift, SonyProtocolEngine.swift,
              SonyCommandDefinitions.swift
Tests/HeadsetCoreTests/   OPPO, Nothing, Soundcore, Bose, Samsung, Xiaomi and Huawei payload, model and session tests,
                          FakeOPPOBuds, FakeNothingBuds, FakeSoundcoreBuds, FakeBoseHeadset, FakeGalaxyBuds, FakeXiaomiBuds,
                          FakeHuaweiBuds
```

`Brands/` is built by the `HeadsetCore` SwiftPM target, Foundation-only, together with the scene logic (`Scenes/SoundScene.swift`, `Automation/SceneAutomation.swift`, `Automation/AutomationURL.swift`). Because the Xcode app target compiles all of `OpenSoundLink/` into one module, type names in `Brands/` must not clash with the app's own; hence the `Headset`, `Sony`, `OPPO`, `Nothing`, `Soundcore`, `Bose`, `Samsung`, `Xiaomi` and `Huawei` prefixes.

---

## 4. Phase 2: moving Sony behind the abstraction

Done on `claude/multi-brand-phase2`, one buildable commit (or two) per step. The plan as written follows; [How it was done](#how-phase-2-was-done) after it records what the code ended up doing where the two differ (the code won).

1. **Shared timers and transport.** Make `MDRScheduler` / `MDRCancellable` / `SonyTransport` typealiases of `HeadsetScheduler` / `HeadsetCancellable` / `HeadsetTransport`, or the other way round, and move `Brands/Common` into `SonyMDRCore`'s sources (or have `SonyMDRCore` depend on `HeadsetCore`). Tests unchanged.
2. **Sony snapshot mapping.** Add `SonyDeviceStatus.headsetSnapshot` (batteries, noise control with the model's `SoundControlSupport` modes, EQ presets from `EqualizerCapability` / `SonyEQPreset`, `wearingStatus` → `wear`, `playbackState` / `volume` → playback, `listeningModes` / `listeningMode` / `backgroundMusicRoom` → `soundStyle`, firmware, model, errors) and the Sony extras list (DSEE, Speak-to-Chat and its options, connection priority, adaptive ambient and sensitivity, NC Optimizer, sound pressure, auto power off, auto pause, voice guidance, general settings, buttons). Pure functions, unit-tested against today's status values.
3. **`SonyDeviceSession: HeadsetDriver`.** Conform with thin forwarding: `setNoiseControl` → `setSoundMode`, `setEqualizerPreset(id:)` already exists, and in phase 2's wider protocol `setVolume` / `playbackControl` / `setSoundStyle` → `setPlaybackVolume` / `playbackControl` / `setListeningMode`. Move the Sony files to `Brands/Sony/`, keeping their names.
4. **Split the manager.** Extract `RFCOMMTransport` and `HeadsetDiscovery` from `SonyBluetoothManager`. The transport takes the service UUID list and timing from the driver. Discovery runs `HeadsetBrandDetector` and creates the driver. A thin `HeadsetController` replaces the manager's public API: it forwards intents to `activeDriver` and the extras to `driver.set(settingID:value:)`. The reconnect series, single-instance rule and diagnostics report stay as they are.
5. **Brand-neutral state.** Rename `SonyHeadphoneState` to `HeadsetState`. It publishes the `HeadsetSnapshot` fields plus `extras` and keeps the computed helpers the UI uses (`displayName`, `primaryBattery`, `statusText`). The UI's ~30 uses of `state.soundMode`, `supportsDSEE`, etc. move to `noiseControl` and `extras`, one page per commit.
6. **Scenes.** `SoundScene` stores `noiseSelection` (mode + level), `equalizerPresetID`, optional bands, and `extras: [settingID: value]`. Decode the old JSON keys (`soundMode`, `ambientLevel`, `dseeEnabled`, …) into the new form once, so saved scenes survive. Applying one still sends only what the current headset reports.
7. **Wire in OPPO.** Add the OPPO rule to discovery, the 300 ms settle and 300 s refresh to its transport timing, and the silent-link fallback to the next service UUID. Put the OPPO session in `HeadsetController`'s factory.
8. **Docs.** Update CLAUDE.md §3–4 and the README (supported models, credits for QuickBuds and Gadgetbridge).

### How phase 2 was done

The app layers are now:

```text
 UI (popover, window, HUD, hotkey, scenes)  reads HeadsetState, calls HeadsetController
 HeadsetController (Bluetooth/)             owns the transport and the active driver; Sony setters go to the Sony session
 HeadsetDiscovery (Bluetooth/)              connect notifications, cached SDP UUIDs → HeadsetBrandDetector
 RFCOMMTransport (Bluetooth/)               one device's IOBluetooth channel; CLAUDE.md 4.6 for every brand
 SonyDeviceSession · OPPODeviceSession · NothingDeviceSession   (Brands/, Foundation-only, tested with fakes)
```

Where the code departs from the plan:

- **Step 1, targets.** `SonyMDRCore` and `HeadsetCore` became one target, `HeadsetCore` (a separate module would need every core type made `public`). The Sony tests stay in `Tests/OpenSoundLinkTests` and import it.
- **Step 3, names.** The protocol's media-key requirement is `sendMediaKey(_:)`, because `sendPlaybackControl(.play)` would be ambiguous between Sony's `PlaybackControl` and `HeadsetPlaybackControl`. The phase 2 requirements (`transportWillOpen(serviceUUID:)`, `onSilentLink`, `set(settingID:value:)`, `setVolume`, `sendMediaKey`, `setSoundStyle`) all have default implementations, so drivers written against the phase 1 protocol compile unchanged. Choice extras use `String` option ids, not `UInt8`.
- **Step 4, transport and timing.** The settle delay and the refresh interval stay in each driver's `Timing` (they're protocol timers, not transport ones); the transport takes only the brand's service UUIDs and its two error texts (Sony's are unchanged). Plain SPP is tried only when a device lists none of the brand's other services. A Sony headset that connects takes over from another brand's earbuds, and other brands need an Audio/Video device class, so a OnePlus phone is never taken for earbuds. Sony's name rule also keeps every name the app matched before ("…WF-C510" anywhere in the name).
- **Step 5, the Sony views stay.** `HeadsetState` keeps the Sony fields and `status`, and the Sony popover and pages keep their own views, so a Sony headset looks and behaves exactly as before (several of those controls are richer than a generic row: drag-to-commit sliders, the band editor, Speak-to-Chat's options, multipoint). For other brands `HeadsetState.apply(_ snapshot:)` marks every Sony feature missing, which hides those views, and new brand-neutral sections (`UI/HeadsetControls.swift`: noise pills with a level picker, EQ preset menu, listening style, wearing, extras on their pages) appear behind `state.isSony == false`. Sony's extras list exists (`sonyExtras`, with `set(settingID:value:)` tested byte for byte against the Sony setters), ready for when the Sony views move to it.
- **Step 6, no rewrite of stored scenes.** Instead of migrating `savedScenes` to new keys once, the stored form is a superset: a Sony scene is written with exactly the keys it always had (byte-identical JSON, same IDs, so `sceneRules` keep pointing at them), and older versions still read scenes this version saved. In memory a scene holds `noiseControl` (mode and level), the EQ preset and bands, and `extras` by setting id; Sony's ambient level, Focus on Voice, DSEE and Speak-to-Chat are extras behind their old accessors and JSON keys. Only what those keys can't say goes under new keys older versions ignore: `noiseMode` (a mode Sony lacks, e.g. adaptive), `noiseLevel` and `extras`. Tests decode today's JSON and pin the written form.
- **Scenes on other brands.** `SceneHeadset` is what the scene logic and `SceneAutomationEngine` need from a headset: a Sony headset answers from its `SonyDeviceStatus` (unchanged rules), other brands from `HeadsetSnapshot` (`plan(for:)`: the noise mode at the scene's level or the mode's first option, a listed EQ preset, extras fitted to the headset). Band levels are applied on Sony only. A scene's summary names EQ presets with Sony's names, since a scene doesn't record its brand.
- **URL scheme and Shortcuts.** `AutomationCommand` keeps `setSoundMode(SoundMode)`; on other brands it maps through `SoundMode.headsetSelection` (Ambient Sound → transparency) to the first option of that mode. `ambient/<n>` is Sony-only.
- **⌥⌘A** cycles Sony's modes exactly as before, and other brands' `noiseControl.modes` in the driver's order (levels skipped).
- **Soundcore's service UUID** ends in a per-model suffix, so discovery reads every 128-bit service class UUID from the cached SDP records, and the transport re-reads them after an SDP query (a full query when none is known yet).
- **Not done:** the popover's now-playing row (Sony's lives on My Device, as before).

### What the popover and window need, for every brand

- **Device header:** battery rings from `batteries` (L / R / Case for earbuds, one ring for over-ear) and the glyph from `form`. These are already brand-neutral in the current views.
- **Sound-mode pills:** `noiseControl.modes`, in the driver's order, with system SF Symbols. Adaptive adds a fourth pill when offered. Levels (`noiseCancellingLevels`) appear as a segmented control under the pills while Noise Cancelling is selected. That control takes the place Sony's ambient slider holds under Ambient Sound, which stays as a Sony extra.
- **EQ:** a preset menu from `equalizer.presets`, with "Custom" for an unknown id, and the band editor only when the bands capability is present.
- **Extras:** generic toggles, pickers and sliders on the pages the driver names. Every Sony control becomes one, so the Sony UI looks the same as today.
- **Playback and wearing:** the popover's now-playing row (play / pause, previous / next, volume) and the wearing line read `playback` and `wear`, and hide when they're nil.
- **HUD and ⌥⌘A:** the HUD shows the lowest bud battery and the current mode name. The hotkey cycles `noiseControl.modes` (levels skipped), so it works for every brand.
- **My Device / About:** model name, firmware, brand display name, and a brand-neutral glyph. No vendor artwork.
- **Activity / diagnostics:** the driver's `log` lines. The report header names the brand, model ID and service UUID.

---

## 5. What needs real earbuds

The OPPO core is tested against a simulated pair built from the documented frames, not against real buds. Someone needs to confirm on hardware:

- The connect path on macOS: that IOBluetooth opens service `079A` (or SPP on realme), and the 8 s silent-link fallback.
- The handshake on a OnePlus pair, a realme pair and an OPPO pair, including a realme model that has no `0x0205` in its bitmap and a T100/T110 (own Seq).
- Battery pushes, including the case with the lid open and closed (the case reports only with the lid open on Buds 4), and the 5-minute re-read.
- Noise-control writes and read-back on each table entry other than the Buds 4 and Air7 Pro, whose owners already confirmed them upstream. The flat (Buds Z2 / Enco X) and Nord Buds 3 Pro layouts come only from the vendor model list.
- EQ preset ids per model, and the `0x0504` change report.
- Low latency on each realme model that offers it: the write, the 1 s read-back and the `05` / `0503` reports. On the Buds 4, Nord Buds 3 Pro, Buds Z2 and Enco Buds2: which switch the bitmap picks (`06` or `28`) and that the read-back agrees.
- Touch controls on each model with rows, the realme Buds T110 first: that `0108` lists every row (a row the table lacks stays hidden; the `gestures not in the buds' table` line names it), that the whole-table write is accepted and read back, that holding both buds is listed as its own `dev 04` entry, and that a neckband's button is the left bud's slots. The `gesture table:` line in Activity shows what the buds hold.
- That answering `0x0500` with the time keeps the Nord Buds 3 Pro connected.
- Multipoint behaviour: the vendor service takes one link per phone, so check that the Mac and a phone can both connect.

### Help us map your earbuds

A model whose EQ ids no source has (the realme Buds T110 and T01 today) can be mapped with one log:

1. Connect the earbuds to the Mac and open the app, so the Activity page shows the connection. Keep the Mac connected.
2. On your phone, open realme Link (or HeyMelody), pick each EQ preset in turn and wait a couple of seconds after each. Write down the order you picked them in.
3. On the Mac, open Activity and use Copy Diagnostics. Lines like `EQ preset id 02 (changed on the buds (0504)) is not in realme Buds T110's table` give the id of each preset you picked, in order. The `command bitmap`, `offered events` and `feature switches` lines say what else the earbuds have.
4. Paste the log with your list of presets in a GitHub issue. With the ids, the presets get added to the table.

If the phone and the Mac can't both be connected, pick the preset on the phone, then connect the Mac: the id read at connect is logged the same way (`(read)`).

### Nothing and CMF

The Nothing core is tested the same way, against simulated buds built from the documented frames. To confirm on hardware:

- **The EQ ids for Voice and More Bass** (`01` and `03`) on any Nothing Ear model: the sources disagree (section 1b). Pick each preset in Nothing X and read `C01F` back.
- The connect path on macOS: that IOBluetooth opens `AEAC4A03…` on every model in the table, including CMF models, which use another RFCOMM channel.
- The handshake: whether `C001` / `F001` is answered, and needed, on Ear (1) and Ear (stick); and that every model answers `C01C`. A model that doesn't falls back to its Bluetooth name.
- Noise-control writes and read-back for each level on Ear (2), Ear (3) and CMF Buds Pro 2. Only High, Off and Transparency have been seen on hardware (Ear (2), CMF Buds 2 Plus); Mid, Low and Adaptive come from the clients' tables. Also that Ear (1) refuses or ignores the values it lacks.
- Wear status from `C00A` and the `E002` push, which only something-x reads, and that Ear (open) sends neither.
- The case battery: Nothing reports the case only while its lid is open (EarA), so the core keeps the last value. Check that a closed lid doesn't send a misleading level.
- CMF listening modes and the payload-only CRC on CMF Buds Pro 2.
- Multipoint: that the Mac can keep the control channel while a phone with Nothing X is also connected.

### Soundcore

The Soundcore core is tested against simulated buds that replay state packets recorded from real devices, not against real buds. Someone needs to confirm on hardware:

- The connect path on macOS: that IOBluetooth opens the vendor service (running an SDP query when the cache is empty), and that plain SPP is never picked for a model that lists the vendor service.
- The state handshake on each table entry (Life Q30, Space Q45, Space A40, Liberty 4 NC, Life P3), and whether any of them needs a settle delay after the channel opens.
- Noise-control writes and read-back on each entry. The two-step writes of the Space Q45 and Liberty 4 NC come from OpenSCQ30's code, not from a capture. Also check that a `06 01` push follows a write.
- Battery pushes and their extra bytes (the Space A40 sends 3), the case battery with the lid open and closed, and whether the 5-minute state re-read is often enough.
- EQ preset writes on the Life Q30 and Life P3, including a Life P3 with only one bud connected (the state then has the second channel as `FF`).
- Model identification: the serial prefixes (the Q30 family reports 3028 or 3029) and the vendor UUID suffix `B` + model number (seen only on the Space A40 so far).
- Multipoint: whether a Mac and a phone can both hold the vendor channel.

### Samsung Galaxy Buds

The Samsung core is tested against simulated buds that start from extended statuses captured from real buds, not against real buds. Someone needs to confirm on hardware:

- The connect path on macOS: which service IOBluetooth opens on each model (`2E73A4AD…` on Buds2 and later, plain SPP on Buds+, Live and Pro), whether a Buds2 or Buds2 Pro sends anything on `2E73A4AD…` (Gadgetbridge and BudsLink use SPP there), and the 8 s silent-link move to SPP.
- That the device-id service (`D908AAB5…86A553DB<id>`) appears in the macOS SDP records, so renamed buds are still recognised.
- The handshake: that the buds push `0x61` when the channel opens, that an empty `0x61` makes them send it again (only BudsLink does this), and that MANAGER_INFO `01 01 22` is enough. Whether the channel stays open without the 5-minute status request.
- Noise-control writes and read-back on each table entry, the ANC level on the Buds Pro and FE, and adaptive on the Buds4 Pro. Also whether the buds always answer with an acknowledgement or a push (the Buds+ ambient write's acknowledgement carries no value in GalaxyBudsClient).
- Charging flags in `0x60` and the extended-status tail (no capture shows a bud charging), and the case battery with the lid closed.
- The touch lock on the Buds+, Live and Pro, and the EQ ids.
- Multipoint: whether a Mac and a phone with Galaxy Wearable can both hold the channel.

### Bose

The Bose core is tested against a simulated headset built from the documented frames and the sources' conformance cases, not against real headphones. Someone needs to confirm on hardware:

- The connect path on macOS: that IOBluetooth's cached SPP record leads to the BMAP channel on every table entry (8 on the QC35, QC45, NC 700 and QuietComfort Headphones; 1 or 2 on the QC Ultra models, which list two SPP records), and that an SDP query fills an empty cache.
- The handshake on each entry: that `00 01` and `00 03` are answered, whether 500 ms is the right settle delay, and that the NC 700 answers its CNC write once `09 02` is sent.
- Noise writes and read-back: the QC35's high / low / off and its mask; the NC 700's scale (shown 0–10, 10 cancelling most); mode switching on each modes model, including how each answers a switch (Result or Processing) and whether a Status follows a button press.
- The mode listing on each modes model: that `1F 01` lists every record and the current mode, and that empty slots are told apart from users' modes.
- EQ writes on the QC45: bosectl's hardware report got refusals for other payload orders, never for `<value> <band>`.
- Battery cells on earbuds: the QC Ultra Earbuds (2nd Gen) mapping, and which cells the QC Earbuds II and QC Earbuds report. Whether any model pushes battery changes, so the 60 s re-read could be longer.
- The QC35's auto-off and voice-prompt writes, and whether the QC35 II accepts the same.
- Multipoint: whether the Mac can hold the channel while a phone with the Bose app is connected (BoseBar reports the channel being busy then).

### Xiaomi and Redmi

- The connect path on macOS: that IOBluetooth finds the `FD2D` service (a 16-bit UUID) in the cached SDP records and opens its channel, on each table model.
- The handshake: that the buds accept our challenge and confirm, whether they challenge back on every model (the session waits 1.5 s if not), and that our answer to theirs is accepted. A Redmi Buds 5 Pro owner's log is the first to get: its PID isn't in any source, and adding it would let a renamed pair be recognised.
- Noise control on the 5 Pro (mode, then level) and the 8 Pro, and the read-back through run info `09`.
- The 8 Pro's ANC depth and transparency levels: a capture with the vendor app stepping through each named level.
- Wearing status: a capture of config `0C` notifications while taking each bud out and putting it back, and into the case.
- The Redmi Buds 6 Lite's noise bytes (`01` noise cancelling, `02` transparency per redmi-buds-linux; swapped per omipods), and the EQ ids of the 6 Lite, 6 and 6 Pro.
- Whether the Mac can hold the channel while a phone with the Xiaomi Earbuds app is connected.

### Huawei and Honor

The Huawei driver is tested against simulated buds that replay the device dumps from OpenFreebuds' tests, not against real buds. Someone needs to confirm on hardware:

- The connect path on macOS: that IOBluetooth's cached SPP record leads to the control channel on each model (OpenFreebuds falls back to channel 1 on most models and 16 on the 4i, 5i, SE and FreeLace Pro; a model listing two SPP records may need the other one), and that the 350 ms settle (2 s on the FreeLace Pro) is enough.
- That the battery read opens the session on every model, and the battery push `01 27`.
- Noise-control writes and read-back on each model: modes, each level (comfort / normal / ultra / dynamic), that a level chosen from Off works as mode-then-level, voice boost on the Pro, Pro 3 and Studio, and that the buds push `2B 2A` after a button press (the FreeLace Pro sends `2B 03` instead).
- EQ ids on the Pro 3 / Pro 4 / Pro 5 / FreeClip (two lists in the source disagree), the FreeBuds 7's Symphony frame, and the Studio's write-only presets.
- Wearing: which of `2B 25`'s two flags is the left earbud, and what `2B 03` types 8 / 9 say with one bud out.
- Battery charging flags (type 3): which flag belongs to which part.
- Each gesture write on each model, especially the writes sent without waiting (touch-and-hold, FreeBuds 7's taps).
- Low latency, auto-pause, sound quality and dual connect on/off, including the low-latency read-back after 1 s.
- Multipoint: whether the Mac keeps the channel while a phone with AI Life (or Honor's app) is connected.
