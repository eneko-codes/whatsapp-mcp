# whatsapp-mcp

A local MCP server, written in Swift, that gives Claude read access to WhatsApp on this Mac and copies attachments into a folder you choose. It never changes WhatsApp's data and has no route to a network.

No Apple framework covers WhatsApp: the app has no scripting dictionary and no App Intents metadata. This server therefore reads WhatsApp's private storage, its SQLite databases and the media files of its attachments, which is a declared exception to using native interfaces only. Removing those databases removes the whole server.

Chats, people, messages and attachments are shown with their row id and a name a person knows them by: a chat by its name, a message by its kind, chat and date, a call by its direction, kind and date. Where WhatsApp keeps nothing, a tool says so instead of approximating.

Not affiliated with or endorsed by WhatsApp or Meta.

## Tools

| Tool | Effect | What it reads or does |
|---|---|---|
| `whatsapp_status` | read | Whether the chat database can be read, and the steps when macOS refuses. |
| `whatsapp_choose_folder` | update | Opens the macOS folder panel, where you choose the folders the server may use. |
| `whatsapp_list_chats` | read | Conversations. |
| `whatsapp_get_chat` | read | The messages of one chat. |
| `whatsapp_search` | read | Messages whose text contains a phrase, or starred messages. |
| `whatsapp_get_message` | read | One message whole: mentions, the quoted message, reactions. |
| `whatsapp_list_media` | read | Attachments, locations and contact cards that were shared. |
| `whatsapp_get_group` | read | A group's dates and member rows. |
| `whatsapp_get_media` | read | The facts of the file behind one attachment. |
| `whatsapp_export_media` | create | Copies attachment files into the folder you chose last. |
| `whatsapp_list_calls` | read | The call history. |
| `whatsapp_list_location_sharing` | read | Live-location sharing. |
| `whatsapp_list_labels` | read | Business labels, and what carries one. |
| `whatsapp_list_address_book` | read | WhatsApp's own copy of the address book. |
| `whatsapp_get_lid_pairings` | read | The pairings WhatsApp stored for a LID or a phone number. |
| `whatsapp_list_channels` | read | Channels. |
| `whatsapp_list_db_tables`, `whatsapp_get_db_schema`, `whatsapp_query_db` | read | The tables, the schema and one `SELECT` of any of the 15 databases named by the `db` argument. |

Only `whatsapp_export_media` writes files, so it can be switched off alone. What is inside a file is not read here: the copy is read by path with apple-image-mcp, apple-pdf-mcp, apple-media-mcp or apple-speech-mcp.

## What it can reach

The server runs inside the App Sandbox. `Resources/entitlements.plist` names, under `/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/`, the 15 database files its tools read, each with its `-wal` and `-shm` file, and the folder `Message/Media/`, all read-only. It names no other file of WhatsApp's folder, so the sandbox keeps `enc-key.dat`, `Axolotl*.sqlite` and every other file out of reach, whatever a tool is asked or a stored path says. `AccessAndLogTests` keeps the list equal to `AllowedDatabase`.

`whatsapp_list_db_tables`, `whatsapp_get_db_schema` and `whatsapp_query_db` therefore reach only what the entitlement allows: the 15 databases of their `db` argument. They read the tables a database declares, through its write-ahead log, with one `SELECT`; `blockedReads` additionally refuses key columns and raw protocol queues.

Writing is the folder you chose last, where each copy is staged under a hidden name and moved into place, never over an existing file, and the log folder. No folder of yours is written into the code or the entitlements: you choose it in the macOS folder panel that `whatsapp_choose_folder` opens, and until you do, `whatsapp_export_media` copies nothing and says so. A chosen folder is open to the server with everything inside it, so choose the narrowest one that serves. The choice is kept in the server's own sandbox container as a security-scoped bookmark and holds after a restart. To withdraw every choice, delete `chosen-folders.plist` from `~/Library/Containers/codes.eneko.whatsapp-mcp/Data/Library/Application Support` and restart Claude.

macOS also protects another app's data until you grant it. It answers a missing grant with a refusal and no dialog, which this server reports as `ACCESS DENIED`, not as a missing file, and the refused access adds an entry, turned off, to System Settings:

1. System Settings → Privacy & Security → Files & Folders.
2. Find the program that runs the server: `whatsapp-mcp` itself under Claude Desktop, the path being the `binary:` line of `whatsapp_status`; the terminal or app that starts it otherwise.
3. Under it, turn on "Data shared by WhatsApp and affiliated apps". It takes effect at once.

If that entry is not there, add the program with + and, inside its entry, only the folder `~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared`. macOS records that folder as two entries, the folder itself and "Data shared by WhatsApp and affiliated apps". The second is the one macOS checks when the server opens WhatsApp's files (`kTCCServiceSystemPolicyAppDataDetailed`); the folder entry is not consulted and can be removed afterwards. Do not use Full Disk Access, which opens the whole disk.

The grant belongs to the exact program, so a copy signed ad hoc needs it again after every rebuild.

## Log

Every call is logged, reads included, to `~/Library/Logs/codes.eneko.mcp/whatsapp-mcp-<date>.jsonl`, kept for 90 days and readable by the account only: the time, the tool, its effect, the kind of object, the name and id of each object, the outcome, the kind of error and the duration. It never holds a message text, a search, a query, a phone number or the value of an argument. A chat or a person is logged by name, or by its kind when its name is a phone number or an address; a message by its kind, chat and date.

## Install

Requires macOS 27.3 or later, Xcode 27 and Swift 6, and WhatsApp for Mac installed and signed in. Run `./scripts/pack.sh`, which builds for Apple silicon, signs with the entitlements, takes WhatsApp's icon from the installed app (never committed) and writes `dist/whatsapp-mcp.mcpb`; open it with Claude. Set `MCPB_SIGN_IDENTITY` to a certificate to keep the permission across rebuilds. Releases carry the source only.

```bash
swift build
swift test
```

The tests use invented databases and files in temporary folders. A manual run against a real database is made on a copy: start the unsigned build with `--database <copy of ChatStorage.sqlite with its -wal and -shm>`.

## Known limits

Run: the entitlement form (a literal file, a folder ending in a slash) against invented files in a folder of its own with an ad hoc signed copy of the server: the databases, their `-wal` and `-shm` and the media folder opened, including the newest rows of a database with a live writer, and `enc-key.dat`, `Axolotl.sqlite` and a file beside the media folder were refused by macOS.

Seen on macOS 27.3: the refused access added the entry "Data shared by WhatsApp and affiliated apps", turned off, and turning it on took effect at once.

Not run: `whatsapp_export_media` into a folder chosen in the panel.

- No LID-to-phone mapping exists in the chat database; `whatsapp_get_lid_pairings` may find a pairing elsewhere, or nothing.
- A transaction WhatsApp has not committed is not visible.
- `whatsapp_query_db` cannot use SQLite's virtual tables or table-valued functions, because they are not tables the database declares.
- Status updates have no tool: their database's structure could not be verified.
- There is no disappearing-message setting, no text for a message deleted for everyone and no meaning for a delivery code, because WhatsApp stores none.
- A media path is reported only when the file is on this Mac; WhatsApp keeps a row after it evicts the file.
- Group membership keeps rows flagged inactive, and the schema does not say what that means.

## Licence

MIT.
