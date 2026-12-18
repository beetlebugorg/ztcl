# CYW43438 network scan: the escan iovar

These are facts for a bare-metal scan on the CYW43438 of the Pi Zero 2 W.
Each fact names its source. The sources are permissive code only.

## Sources and licenses

- [WHD] Infineon wifi-host-driver, github.com/Infineon/wifi-host-driver, tree `WHD/COMPONENT_WIFI6/`.
  Each source file has `SPDX-License-Identifier: Apache-2.0`.
  The top `LICENSE.txt` of the repo is an Infineon end user license agreement.
  The facts below come only from files with the Apache-2.0 header.
- [CYW43] georgerobotics/cyw43-driver, github.com/georgerobotics/cyw43-driver.
  `LICENSE` is MIT, and each file has `SPDX-License-Identifier: MIT`.
- [EMB] embassy-rs `cyw43` crate, github.com/embassy-rs/embassy, folder `cyw43/`.
  `Cargo.toml` has `license = "MIT OR Apache-2.0"`.
- [PEX] raspberrypi/pico-examples, `pico_w/wifi/wifi_scan/picow_wifi_scan.c`, BSD-3-Clause.

## 1. The request

- The iovar name is `escan`. It is a SET of `WLC_SET_VAR` with the name, a NUL, and the struct.
  [WHD `src/include/whd_wlioctl.h`: `IOVAR_STR_ESCAN "escan"`; CYW43 `src/cyw43_ll.c` `cyw43_ll_wifi_scan`]
- All fields of the struct are little-endian. WHD converts each field with `htod32`/`htod16` (host to dongle).
  [WHD `src/whd_wifi_api.c` `whd_wifi_scan`]
- The struct `wl_escan_params_t` is `version` u32, `action` u16, `sync_id` u16, then `wl_scan_params_t params`.
  [WHD `src/include/whd_wlioctl.h`]
- `wl_scan_params_t` is: `ssid` (`wlc_ssid_t`: `SSID_len` u32 + `SSID[32]`), `bssid[6]`, `bss_type` i8, `scan_type` i8,
  `nprobes` i32, `active_time` i32, `passive_time` i32, `home_time` i32, `channel_num` i32, `channel_list[]` u16.
  [WHD `src/include/whd_wlioctl.h`]
- The struct has natural alignment, with no packing. The byte offsets are:

  | Offset | Size | Field |
  |---|---|---|
  | 0 | 4 | version = 1 (`ESCAN_REQ_VERSION`) |
  | 4 | 2 | action = 1 (`WL_SCAN_ACTION_START`) |
  | 6 | 2 | sync_id |
  | 8 | 4 | SSID_len (0 = all networks) |
  | 12 | 32 | SSID |
  | 44 | 6 | bssid (ff:ff:ff:ff:ff:ff = any) |
  | 50 | 1 | bss_type (2 = any) |
  | 51 | 1 | scan_type (0 = active, 1 = passive) |
  | 52 | 4 | nprobes (-1 = firmware default) |
  | 56 | 4 | active_time ms (-1 = default) |
  | 60 | 4 | passive_time ms (-1 = default) |
  | 64 | 4 | home_time ms (-1 = default) |
  | 68 | 4 | channel_num (0 = all channels) |
  | 72 | 2 each | channel_list (chanspecs) |

  [offsets computed from WHD `wl_escan_params_t`; the same layout is in CYW43 `src/cyw43_ll.h` `cyw43_wifi_scan_options_t` and EMB `src/structs.rs` `ScanParams` (`#[repr(C)]`)]
- `WL_SCAN_PARAMS_FIXED_SIZE` is 64. WHD sends 8 + 64 = 72 bytes with no channel list.
  [WHD `whd_wlioctl.h`; `whd_wifi_scan`: `param_size = offsetof(wl_escan_params_t, params) + WL_SCAN_PARAMS_FIXED_SIZE`]
- CYW43 sends `sizeof(cyw43_wifi_scan_options_t)`, which is 76 bytes. EMB sends `ScanParams::SIZE`, also 76 bytes. Both work.
  [CYW43 `cyw43_ll_wifi_scan`; EMB `src/control.rs` `scan`]
- `version` = 1, `action` = 1 (START). Other actions: 2 = CONTINUE, 3 = ABORT.
  [WHD `whd_wlioctl.h`: `WL_SCAN_ACTION_*`, `ESCAN_REQ_VERSION 1`]
- To stop a scan, send `escan` with version 1, action 3, and all other bytes zero.
  [WHD `whd_wifi_stop_scan`]
- `sync_id`: WHD and CYW43 leave it 0. EMB sets it to 1. The value comes back in the result header.
  [WHD `whd_wifi_scan` (memset 0); CYW43 `opts->_ = 0`; EMB `sync_id: 1`]
- `bss_type` values: 0 = independent (ad hoc), 1 = infrastructure, 2 = any.
  [WHD `whd_wlioctl.h`: `WL_BSSTYPE_*`]
- `scan_type` values: 0 = active, 1 = passive, 0x04 = prohibited channels, 0x08 = no BSSID filter.
  [WHD `inc/whd_types.h` `whd_scan_type_t`; `whd_wlioctl.h`: `WL_SCANFLAGS_PASSIVE 0x01`]
- Full 2.4 GHz scan, the values of the reference drivers: version 1, action 1, SSID_len 0, bssid all 0xff,
  bss_type 2, scan_type 0, nprobes/active/passive/home = -1, channel_num 0.
  [CYW43 `cyw43_ll_wifi_scan`; WHD `whd_wifi_scan_synch` calls `whd_wifi_scan` with ACTIVE, ANY, no SSID, no channel list]
- `channel_num` 0 scans all channels of the country of the chip. No source lists channels for a plain 2.4 GHz scan.
  [CYW43, EMB: `channel_num: 0`]
- `channel_num` low 16 bits = the number of channels. Bits 16 and up = the number of SSIDs.
  [WHD `whd_wlioctl.h`: `WL_SCAN_PARAMS_COUNT_MASK 0x0000ffff`, `WL_SCAN_PARAMS_NSSID_SHIFT 16`]
- A channel list entry is a chanspec. A 20 MHz 2.4 GHz chanspec is `channel | 0x1000`. Example: channel 1 = 0x1001.
  [WHD `whd_chip_constants.c`: for chip 43430, BW_20 = 0x1000, BAND_2G = 0x0000, CTL_SB_NONE = LLL = 0; `whd_wifi_api.c` list `0x1001 ... 0x100B`]

## 2. The result

- The result event is `WLC_E_ESCAN_RESULT` = 69.
  [WHD `inc/whd_events.h`; CYW43 `cyw43_ll.h` `CYW43_EV_ESCAN_RESULT (69)`; EMB `src/events.rs`]
- The firmware sends one event for each BSS with status PARTIAL = 8.
  [WHD `whd_events.h` `WLC_E_STATUS_PARTIAL 8`; CYW43 `cyw43_ctrl.c`: status 8 = partial result]
- The last event has status SUCCESS = 0. It marks the end of the scan and has no BSS to use.
  [WHD `whd_wifi_scan_events_handler`; CYW43 `cyw43_ctrl.c`: status 0 = scan complete]
- Status 4 (ABORT), 9 (NEWSCAN, a new scan replaced this scan), and 10 (NEWASSOC, an association is in progress) end the scan with no more results.
  [WHD `whd_events.h`; `whd_wifi_scan_events_handler` reports `WHD_SCAN_ABORTED` for these]
- Ignore other status values. WHD returns at once for each status that is not PARTIAL.
  [WHD `whd_wifi_scan_events_handler`]
- The 48-byte event header (`wl_event_msg`) comes first. Its fields are big-endian.
  [CYW43 `cyw43_ll_parse_async_event`: `cyw43_be32toh` on event_type, status, reason; scan data at `ev + 48`]
- The event data is `wl_escan_result_t`: `buflen` u32, `version` u32, `sync_id` u16, `bss_count` u16, then `wl_bss_info_t bss_info[]`.
  The header is 12 bytes. The data is little-endian (`dtoh32`, `dtoh16`).
  [WHD `whd_wlioctl.h`; `whd_wifi_scan_events_handler`; CYW43 `cyw43_ll_wifi_parse_scan_result`]
- `bss_count` is 1 in each PARTIAL event. WHD drops an event with another count.
  [WHD `whd_wifi_scan_events_handler`: `whd_minor_assert("More than one result returned by firmware", bss_count == 1)`]
- `wl_bss_info_t` version is 109 (`WL_BSS_INFO_VERSION`). WHD drops a record with another version.
  [WHD `whd_wlioctl.h`; `whd_wifi_scan_events_handler`]
- `wl_bss_info_t` offsets (bytes from the start of the record, natural alignment, size 128):

  | Offset | Size | Field |
  |---|---|---|
  | 0 | 4 | version (109) |
  | 4 | 4 | length: bytes of this record, IEs included |
  | 8 | 6 | BSSID |
  | 14 | 2 | beacon_period |
  | 16 | 2 | capability |
  | 18 | 1 | SSID_len |
  | 19 | 32 | SSID |
  | 51 | 1 | pad |
  | 52 | 4 | rateset count |
  | 56 | 16 | rates (500 kbit/s units) |
  | 72 | 2 | chanspec |
  | 74 | 2 | atim_window |
  | 76 | 1 | dtim_period |
  | 77 | 1 | pad |
  | 78 | 2 | RSSI, i16, dBm |
  | 80 | 1 | phy_noise, i8 |
  | 81 | 1 | n_cap |
  | 82 | 2 | pad |
  | 84 | 4 | nbss_cap |
  | 88 | 1 | ctl_ch |
  | 89 | 3 | pad |
  | 92 | 4 | reserved32 |
  | 96 | 1 | flags |
  | 97 | 1 | vht_cap |
  | 98 | 2 | pad |
  | 100 | 16 | basic_mcs |
  | 116 | 2 | ie_offset |
  | 118 | 2 | pad |
  | 120 | 4 | ie_length |
  | 124 | 2 | SNR |
  | 126 | 2 | tail pad |

  [WHD `inc/whd_types.h` `struct wl_bss_info_struct` (not in a `#pragma pack` block); CYW43 `cyw43_scan_result_internal_t`; EMB `structs.rs` `BssInfo` comments: `ie_offset` at 116, `ie_length` at 120, size 128]
- The IEs start at `record + ie_offset` and are `ie_length` bytes. `ie_offset` counts from the start of the record (the `version` field).
  [WHD `whd_types.h` comment "offset at which IEs start, from beginning"; `whd_wifi_scan_events_handler`]
- EMB notes that a CYW43439 reports `ie_offset` 128. [EMB `structs.rs`]
- Channel: for a non-HT BSS, use `chanspec & 0xff`. For an HT BSS (`n_cap` != 0), use `ctl_ch`.
  The chanspec of a 40 MHz BSS names the center, not the control channel.
  [WHD `whd_wifi_scan_events_handler`; `whd_chip_constants.h` `WL_CHANSPEC_CHAN_MASK 0x00ff`]
- CYW43 uses only `chanspec & 0xff` for the channel. [CYW43 `cyw43_ll_wifi_parse_scan_result`]
- For chip 43430, the band mask of a chanspec is 0xc000, and 2.4 GHz is 0x0000.
  [WHD `whd_chip_constants.c` `get_wl_chanspec_band_mask`, `get_wl_chanspec_band_2G`]
- `flags` bit 0x04 (`WL_BSS_FLAGS_RSSI_ONCHANNEL`) is set when the RSSI came on the channel of the BSS.
  WHD drops a record without this bit. The comment says that off-channel results come only with DSSS at 1 and 2 Mbit/s.
  [WHD `src/include/whd_types_int.h`; `whd_wifi_scan_events_handler`]
- `capability` bit 0x0010 is Privacy. [WHD `whd_wlioctl.h` `DOT11_CAP_PRIVACY`; CYW43 `cyw43_ll.c`]

## 3. Security: open, WPA2, WPA3

- Walk the IEs as TLVs: id (1 byte), length (1 byte), data. [CYW43 `cyw43_ll_wifi_parse_scan_result`]
- The RSN IE has id 48. [CYW43 `DOT11_IE_ID_RSN (48)`; WHD `whd_parse_dot11_tlvs(cp, len, DOT11_IE_ID_RSN)`]
- The WPA (version 1) IE is a vendor IE, id 221, whose data starts with 00 50 F2 01. [CYW43 `DOT11_IE_ID_VENDOR_SPECIFIC (221)`, `WPA_OUI_TYPE1`]
- RSN IE data: version u16, group cipher suite (4 bytes), pairwise count u16 LE, pairwise suites (4 bytes each), AKM count u16 LE, AKM suites (4 bytes each).
  Each suite is the OUI 00 0F AC and a type byte.
  [CYW43 `cyw43_ll_wifi_parse_ie_auth`, `IE_AUTH_GROUP_CIPHER_OFFSET 7`, `IE_AUTH_PAIRWISE_CIPHER_COUNT_OFFSET 8`, `IEEE_802_11_OUI "\x00\x0F\xAC"`; WHD `whd_wifi_scan_events_handler`]
- AKM type 2 = PSK (WPA2-Personal). AKM type 6 = PSK-SHA256 (WPA2). AKM type 8 = SAE (WPA3-Personal). AKM type 9 = FT-SAE (WPA3). AKM type 1 = 802.1X (Enterprise).
  [CYW43 `akm_suite_t` enum: PSK = 2, PSK_SHA256 = 6, SAE_SHA256 = 8, FT_SAE_SHA256 = 9; WHD handler maps the same values]
- A BSS with AKM 2 and AKM 8 is WPA2/WPA3 transition mode. [CYW43 `CYW43_AUTH_WPA3_WPA2_AES_PSK` = WPA3 | WPA2 flags]
- Group or pairwise cipher type 4 = CCMP (AES). Type 2 = TKIP. [WHD handler: `WHD_CIPHER_CCMP_128`, `WHD_CIPHER_TKIP`; CYW43 `cyw43_ll_wifi_parse_ie_auth`]
- Decision of WHD: RSN IE present → WPA2/WPA3 from the AKMs. Else WPA IE present → WPA. Else Privacy bit set → WEP. Else → open.
  [WHD `whd_wifi_scan_events_handler`, the security section]
- CYW43 sets a WEP flag whenever the Privacy bit is set, also with an RSN IE. [CYW43 `cyw43_ll_wifi_parse_scan_result`]

## 4. Traps

- Enable event 69 in the event mask, or no scan result comes.
  [EMB `control.rs`: `self.events.mask.enable(&[Event::ESCAN_RESULT])` before the iovar]
- The mask iovar is `bsscfg:event_msgs`: a u32 bsscfg index (0 for STA), then the mask bytes.
  Event N is bit (N % 8) of byte (N / 8). Event 69 is byte 8, bit 5 (0x20).
  [WHD `src/whd_events.c` (`data[0] = ifp->bsscfgidx`), `src/include/whd_utils.h` `setbit`; CYW43 `cyw43_ll.c` `CLR_EV`]
- WHD uses a 16-byte mask (`WL_EVENTING_MASK_LEN 16`). CYW43 sends 19 mask bytes. [WHD `whd_wlioctl.h`; CYW43 `cyw43_ll.c`]
- Each PARTIAL event holds one BSS of 128 bytes plus its IEs. The full event is 48 + 12 + `length` bytes, after the SDPCM and BDC headers.
  [layout above]
- CYW43 receives each packet in a 2048-byte buffer (`spid_buf[2048]`). [CYW43 `src/cyw43_internal.h`]
- `WLC_IOCTL_MAXLEN` is 8192. [WHD `whd_wlioctl.h`]
- Check the record before use. WHD drops it when `SSID_len` > 32, when `ie_offset` < 128, or when `ie_offset + ie_length` > `length`.
  [WHD `whd_wifi_scan_events_handler`; CYW43 checks `ie_offset + ie_length > length`]
- The event data of CYW43 is 2-byte aligned. CYW43 copies it to an aligned place before it reads u32 fields. [CYW43 `cyw43_ll_parse_async_event` comment]
- No source removes duplicate BSS records. WHD, CYW43, EMB, and PEX pass each PARTIAL record to the caller.
  [WHD `whd_scan_result_handler`; CYW43 `cyw43_ctrl.c`; EMB `Scanner::next`; PEX `scan_result`]
- A scan takes between 1 and 10 seconds. [WHD `inc/whd_wifi_api.h`, doc of `whd_wifi_scan`]
- `home_time` is the time on the home channel between the scan channels, for a scan while associated.
  [WHD `whd_wifi_scan`: from `scan_home_channel_dwell_time_between_channels_ms`]
- An association in progress aborts the scan with status 10 (NEWASSOC). A new escan aborts the old scan with status 9 (NEWSCAN).
  [WHD `whd_events.h`]
- A scan on some channels can also report a strong BSS of a nearby channel. [WHD `whd_wifi_api.h`, note on `whd_wifi_scan`]
- CYW43 brings the interface up (`WLC_UP`) before a scan. [CYW43 `cyw43_ctrl.c` `cyw43_ensure_up`]

## Not confirmed

- That the firmware sends the same BSSID more than once in one scan. No source says it. The sources do not remove duplicates.
- The firmware default dwell times and probe count for the value -1.
- The exact channel set of `channel_num` 0. It depends on the country setting of the firmware.
