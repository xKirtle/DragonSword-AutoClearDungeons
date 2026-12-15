# Research: skipping the run (C++ mode)

Goal: grant a Hunt / Raid / dungeon's normal rewards without loading the map, by making the game's built-in
server (`FDsClientServerEmulator`) process a run as if it had been played ("Replay"). Fallback if the server refuses:
grant rewards through its developer commands ("Grant").

Addresses are for the build of 2026-12-10 (`DSClient-Win64-Shipping.exe`, 164,845,464 bytes, image base
0x140000000). They change with every game update; the mod must find them by byte pattern.

## Message schema

`proto/` holds the game's protobuf schema, extracted from the descriptors embedded in the executable
(`protodump.py`). Client to server is `GCPACKET` (`GC2WS_*`), server to client is `WSPACKET` (`WS2GC_*`).

| Message | ID | Fields |
| --- | --- | --- |
| `GC2WS_MATCHING_START_REQ` | 1112 | type, cid, revision, devops_key, retry, is_strict_devops_key, match_region |
| `GC2WS_DUNGEON_LOADING_DONE_REQ` | 1115 | none |
| `GC2WS_DUNGEON_GAME_END_REQ` | 1116 | play_end_type |
| `GC2WS_SOLO_DUNGEON_COMPLETE_REQ` | 1145 | **none**: the server uses its own record of the current run |
| `GC2WS_SOLO_DUNGEON_LEAVE_REQ` | 1147 | leave_type |
| `GC2WS_SOLO_DUNGEON_RETRY_REQ` | 1148 | none |
| `GC2WS_SEND_SYS_CMD_REQ` | 1008 | cmd (developer command string) |
| `WS2GC_MATCHING_START_RES` | 3102 | ret, cid, ... |
| `WS2GC_DUNGEON_GAME_END_NTY` | 3109 | ret, region_cid, play_end_type, reward_item_info_list, drop_item_info_list |

So a fake completion must first put the server into "in this run" state (matching start, probably loading done),
without the client travelling to the map.

## Client send functions

- `0x146084200`: sends `SOLO_DUNGEON_COMPLETE_REQ` (no arguments). Builds the message, then either hands it to an
  in-process path (`0x14656b640` on the object at `[0x1496feee0]+0x28`) when `0x14492cde0()` is true, or calls the
  generic sender `0x146055490(packet_id, &message)`.
- `0x146055490(id, msg)`: generic client send, 172 callers (one generated function per message).
- `0x145fb0f82`: the only caller of the solo-complete sender, inside a large switch over dungeon/end types (the
  client's game-end logic).

## Developer commands

The server has a long list of developer commands (`add_item`, `add_gold`, `add_exp`, `teleport_single_dungeon`,
`complete_crack_dungeon`, `show_server_time`, ...), reached through `GC2WS_SEND_SYS_CMD_REQ`. None completes a solo
dungeon directly.

## Tools

- `protodump.py`: dumps the embedded protobuf schema.
- `disasm.py <addr> [before] [count]`: disassembles around an address (capstone).
- `xref.py <addr>...`: finds direct calls/jumps to an address (numpy).
- `idscan.py <id>...`: finds instructions using a packet ID as an immediate.
- Ghidra 12.2 (Java 25) project in `C:\Users\User\Tools\ghidra_proj`, for decompiling.

## Teleports (15 Dec 2026)

Entering a run (`Enter_i`, teleport type 5) and leaving it (`Leave_i`, type 2) each leave a **pending teleport** on the
server (player+8+0x90 = type). A second teleport while one is pending fails with 0xbc4. The game clears it by sending
`GC2WS_TELEPORT_COMPLETED_REQ` (id 1241, no fields) once the new map is loaded:

- client sender `FUN_146087e00()` (no arguments; offline it calls the server directly), called from the client's
  `WS2GC_TELEPORT_RES` handler `FUN_146025a10` after the travel
- server `FUN_14656b8d0(player)` → `FUN_146579770(player+8)`: a switch on the pending type (5/6: move the server-side
  player into the dungeon instance; 2/3/8/9/0xb: back to the field), then clears the pending type

So a skip is: SoloEnter → TELEPORT_COMPLETED → LoadingDone → Complete → Leave → TELEPORT_COMPLETED, with the client
handlers for CONNECT, LOADING, GAME_END, LEAVE_RES and TELEPORT_RES blocked so the game does not travel.
