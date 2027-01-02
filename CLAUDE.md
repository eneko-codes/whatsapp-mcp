# CLAUDE.md

## Data rule

Nothing is written to WhatsApp's container (`~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared`) by this server's code, and no send capability exists. One thing changes there regardless: reading a database in WAL mode records the reader in its `-shm` index file. It holds no messages and cannot be avoided without `immutable=1`, which hides the newest messages and is used only when the `-wal` and `-shm` are not both there. Do not reintroduce `immutable=1` for a live database. Do not print, log or commit real message text, contact names or phone numbers.

Tests run against fakes, fixture databases and invented files in temporary folders, never the owner's chat store or a folder of the owner's. A test that exports passes `MediaExporter` a `ChosenFolders` that holds a folder of its own.

Debugging against live data is the owner's call, never yours: ask in chat as an explicit choice, saying what you will run, which live data it touches and what it creates or changes. The gentle route is a copy of the store in a folder you made, read by the unsigned build with `--database`; the signed binary's sandbox cannot open it. `whatsapp_export_media` writes into the folder the owner chose last even then.

## What is particular here

- **Private storage, a declared exception.** No public macOS interface returns WhatsApp's data. The schema is undocumented: readers name the tables and columns they need and report a missing one as a changed schema, never as an empty chat.
- **The sandbox is the lock on key material.** `Resources/entitlements.plist` names each database file of `AllowedDatabase` with its `-wal` and `-shm`, and `Message/Media/`, read-only; `AccessAndLogTests` keeps the list equal to the enum. A new database or media folder is added to both in the same change. `MediaFiles.contained` and `AllowedDatabase` are a second check, not the first. Never widen the entitlement to the container.
- **What can never be read**: `enc-key.dat`, `Axolotl*.sqlite`, Signal key material, `BotPKICRL*`, `*.lock`, `Logs`. The caller names a database from the enum, never a path; `blockedReads` refuses key columns and raw queues inside the allowed databases, and `ReadPolicy` reads only columns of tables the database declares.
- **macOS refuses with `EPERM` on `open(2)` while `stat` works**, so `FileAccess.probe` and `OpenFailure.isPermissionDenied` turn it into `accessDenied`, never "not found". Do not write a sentence saying no permission is needed. The grant is per exact program.
- **Reactions and quotes** are protocol-buffers blobs with no published schema; `MessageExtras` names the field numbers it was checked against, and a blob it does not recognise yields nothing.
- **Apart from its log, the one place this server writes** is the folder the person chose last (`ChosenFolders.destination`, read on each call), directly: only `whatsapp_export_media`, as a copy staged under `.whatsapp-export-<UUID>` and moved into place, a taken name getting a number. The source must be inside `Message/Media/` after links are resolved and a regular file. A copy already running cannot be interrupted: past `Configuration.callTimeout` the call is abandoned with `ToolError.exportTimedOut`. A new write location means amending this section first.
- **The log**: `ObjectNames` builds the name of each object for the call log. A chat or person whose name looks like a phone number or an address is logged by kind, and a message by its kind, chat and date; text, queries and phone numbers never go in.
- **Every `sqlite3_open_v2` is `SQLITE_OPEN_READONLY`.** No third-party dependency.

## Commands

```bash
swift build
swift test
./scripts/pack.sh
```
