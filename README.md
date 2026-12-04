<p align="center">
  <img src="extension/icon.png" width="128" height="128" alt="whatsapp-mcp icon">
</p>

# whatsapp-mcp

A local MCP server, written in Swift, that gives Claude **read access** to WhatsApp on this
Mac. It never changes WhatsApp's data.

Reads come from WhatsApp's own local SQLite databases, opened read-only and read through
their write-ahead log, and
from the media files under WhatsApp's `Message/` folder. There is no tool here that sends,
edits or deletes anything — no shortcut, no Apple event, and no route to WhatsApp's network
or to any other. The goal is the opposite one: to get as much out of what WhatsApp already
keeps on this Mac as it allows.

The tools. The chat store: `whatsapp_status`, `whatsapp_list_chats`, `whatsapp_get_chat`,
`whatsapp_search`, `whatsapp_get_message`, `whatsapp_list_media`, `whatsapp_get_group`. Attachments: `whatsapp_get_media`,
`whatsapp_view_media`, `whatsapp_transcribe_audio`. The rest of the container: `whatsapp_list_calls`,
`whatsapp_list_location_sharing`, `whatsapp_list_labels`, `whatsapp_list_address_book`, `whatsapp_lookup_lid`, `whatsapp_list_channels`.
And a read-only escape hatch over any allow-listed database: `whatsapp_list_db_tables`, `whatsapp_get_db_schema`,
`whatsapp_query_db`.

**It keeps nothing.** The only file it ever makes is a scratch folder for converting audio,
in `~/Library/Caches/whatsapp-mcp/`, deleted when the call ends. No database content and no
transcript is stored. Nothing is written into WhatsApp's container; the one thing a read
changes there is a database's `-shm` index file, which SQLite uses to coordinate readers
and which holds no messages.

A message reads as what it is — text with its mentions resolved, a photo, a voice note with
its length, a sticker, a document, a shared location with its coordinates, a shared contact
with its vCard, a link with its preview, a group event, or a message deleted for everyone. A
reply shows the message it quotes, and a message shows who reacted to it and with which emoji.
Where WhatsApp keeps nothing, these tools say so instead of approximating.

Not affiliated with or endorsed by WhatsApp or Meta.

## Tools

| Tool | What it does |
|---|---|
| `whatsapp_status` | Checks whether WhatsApp's local database can be read. It reads no messages. |
| `whatsapp_list_chats` | Lists conversations. Archived and hidden chats are listed only with 'include_archived' or 'include_hidden'. A chat's id is a row number of a local database and cannot be guessed or rebuilt. |
| `whatsapp_get_chat` | Reads the messages of one chat; 'from_date' and 'to_date' bound them by date. |
| `whatsapp_search` | Finds the messages whose text contains a phrase, across every chat or within one, ignoring case and accents, so "angel" finds "Ángel". Only text is searched: a photo, a sticker or a voice note with no caption has none. With starred_only=true the phrase can be left out, which lists every starred message of every chat; WhatsApp stores only that a message is starred, not who starred it or when. |
| `whatsapp_get_message` | Reads everything this database holds about one message. |
| `whatsapp_list_media` | Lists what was shared rather than said: photos, videos, GIFs, stickers, voice notes, audio files, documents, shared locations and shared contact cards. Voice notes and audio files are separate kinds. It never opens a file. |
| `whatsapp_get_group` | Reads what this server can read about one group chat. The member table is not a snapshot of who is in the group today: it keeps rows flagged inactive, so somebody who has left most likely still appears, marked inactive, and the database does not state what inactive means. A name is WhatsApp's own profile name first, a phone number for a plain phone address, and otherwise the address unchanged, never a name from the system address book. |
| `whatsapp_get_media` | Reads the facts about the file behind one attachment. It opens the file only to hash it. |
| `whatsapp_view_media` | Shows what is inside one attachment that is under WhatsApp's Message folder on this Mac. The file is only read, and nothing is kept. A voice note or an audio file is not played. |
| `whatsapp_transcribe_audio` | Turns one voice note, one audio file or the sound of one video into text with the speech recognition built into macOS, entirely on this Mac: nothing is sent anywhere and no language model is downloaded. The recording is given by 'message_id' or by a 'path' under WhatsApp's Message folder, one of them. 'language' is required as a full tag (es-ES, en-US), because macOS cannot detect the language. Nothing is stored, so every call recognises the whole recording again. On macOS 27 voice notes, MP3 and M4A open directly; a video's sound track, other containers and possibly voice notes on older macOS need ffmpeg installed. |
| `whatsapp_list_calls` | Lists the voice and video calls of WhatsApp's call history; 'from_date' and 'to_date' narrow them by date. Read live from the database, through WhatsApp's write-ahead log; the answer says which database and when. |
| `whatsapp_list_location_sharing` | Lists live-location sharing. The coordinates sit in a binary field that this server does not decode. Read live from the database, through WhatsApp's write-ahead log; the answer says which database and when. |
| `whatsapp_list_labels` | Lists the WhatsApp Business labels or, with 'label_id', what carries one label. Labels exist only on accounts that use them. Read live from the database, through WhatsApp's write-ahead log; the answer says which database and when. |
| `whatsapp_list_address_book` | Looks up people in WhatsApp's own copy of your address book, by name: full, given and last name, business name, phone number, LID, WhatsApp id, username and 'about' text. Matching ignores case and accents. It is WhatsApp's own table and can disagree with any other address book. Read live from the database, through WhatsApp's write-ahead log; the answer says which database and when. |
| `whatsapp_lookup_lid` | Looks up one …@lid address or one phone number in WhatsApp's LID and extended-chat databases. Finding nothing means that WhatsApp stored no pairing for that value on this Mac, not that none exists; the coverage of these tables has not been measured. Read live from the database, through WhatsApp's write-ahead log; the answer says which database and when. |
| `whatsapp_list_channels` | Lists the WhatsApp channels this Mac knows about, by name; matching on the name ignores case and accents. Read live from the database, through WhatsApp's write-ahead log; the answer says which database and when. |
| `whatsapp_list_db_tables` | Lists the tables and views of one of WhatsApp's local databases (chat store, contacts, call history, labels, locations, stickers, status, channels and the rest). Reads the database live, through WhatsApp's write-ahead log, so the newest rows are included; the answer says when it was read. Only the tables the database itself declares can be read — not SQLite's internal ones, such as raw pages. |
| `whatsapp_get_db_schema` | Reads the CREATE statements of one database, or of one table and its indexes with 'table'. The schema is WhatsApp's own and undocumented. Reads the database live, through WhatsApp's write-ahead log, so the newest rows are included; the answer says when it was read. Only the tables the database itself declares can be read — not SQLite's internal ones, such as raw pages. |
| `whatsapp_query_db` | Runs one SELECT (or WITH … SELECT) statement against one of WhatsApp's databases. A long-running statement is stopped. Column names are WhatsApp's and change between versions. Reads the database live, through WhatsApp's write-ahead log, so the newest rows are included; the answer says when it was read. Only the tables the database itself declares can be read — not SQLite's internal ones, such as raw pages. |

## Install

### Requirements

- macOS 15 or later to run it. Transcription (`whatsapp_transcribe_audio`) needs macOS 26 or later;
  everything else works on 15.
- Xcode 26 or later to build it: the transcription code uses the macOS 26 SDK, so an older
  SDK does not compile, even though the result runs on macOS 15. Swift 6.0 or later.
- WhatsApp for Mac, installed and signed in — this server reads its local database and never
  talks to WhatsApp's own servers

Reading WhatsApp's data needs **Full Disk Access** for this server's program on recent macOS,
and macOS ties that grant to the exact program: a copy signed ad hoc (the default) needs it
again after every rebuild or update — see [Permissions](#permissions).

#### Transcription

- macOS 26 or later, and the speech model for your language installed (System Settings →
  Keyboard → Dictation). A language that is supported but not installed is reported; nothing is
  downloaded.
- `ffmpeg`, only for a video's sound track and containers macOS cannot open (on macOS 27
  WhatsApp's own Ogg Opus voice notes, MP3 and M4A open without it; older versions are untested): `brew install ffmpeg`, or
  `--ffmpeg /path/to/ffmpeg`. It is run on one file whose format is decided here from its first
  bytes and passed with `-f`; a playlist or any other file is refused, because a playlist can
  name other files for ffmpeg to read.
- Basque and Catalan were not in the engine's list when this was written, and macOS does not
  detect the language, so `whatsapp_transcribe_audio` requires one; the error lists what the engine
  offers. A bare language (`es`) is accepted only when there is a single model for it, never
  picked for you from several.

### Build and install

Releases on GitHub carry the source only, with no package, so you build the package yourself. With Xcode or its command line tools installed, run `./scripts/pack.sh` from the repository folder. It builds the release binary for Apple silicon, signs it and writes `dist/whatsapp-mcp.mcpb`. Then open `dist/whatsapp-mcp.mcpb` with Claude Desktop: double-click it, or choose Settings › Extensions › Advanced settings › Install Extension.

### Signing

The Swift build leaves a signature made by the linker. macOS treats a binary signed that way as signed by nobody and never shows it a permission dialog, so the packaging script always signs the binary again.

Unless told otherwise, it signs ad hoc: a signature with no certificate behind it. That is enough for macOS to run the server and to ask for the permissions it needs. But an ad-hoc signature carries no designated requirement, so macOS ties each permission to the hash of that one binary and asks again after every rebuild.

To keep permissions across rebuilds, sign with a certificate of your own: set `MCPB_SIGN_IDENTITY` to its name or its hash before running the script. Moving from ad hoc to a certificate, or from one certificate to another, costs one fresh round of permission dialogs.

### Set up

#### Permissions

On recent macOS (observed on macOS 27) another app's data folder is protected:
`~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared` can be seen but not opened by
a program that has not been granted **Full Disk Access**. macOS answers that with a refusal
(`EPERM`), and this server reports it as one — `ACCESS DENIED` in `whatsapp_status` and the
same steps in every tool — and not as "not found".

1. System Settings → Privacy & Security → **Full Disk Access**.
2. Turn on, or add with **+**, the program that runs the server. Under Claude Desktop that is
   `whatsapp-mcp` itself (Claude runs extensions through its own helper, which makes the
   server its own program to macOS); the path is on the `binary:` line of `whatsapp_status`.
   If you start the server by hand, it is the terminal or app you started it from.
3. Quit that app completely and open it again.

**Repeat this after every update of an ad-hoc build.** The grant belongs to the exact program:
a rebuilt `whatsapp-mcp` signed ad-hoc is a new program to macOS, and so is a new version of
whatever app launches it (Claude Code lost its own grant this way when it updated). A build
signed with a stable identity (see [Signing](#signing)) should keep the grant across rebuilds;
if `whatsapp_status` says ACCESS DENIED after an update, grant it again. A certificate's subject
carries the name of whoever holds it, which is one more reason no binary is ever attached to a
release or published anywhere: GitHub releases carry the source only.

**Uninstalling:** remove the extension in Claude, remove the `whatsapp-mcp` entry from Full
Disk Access, and delete `~/Library/Caches/whatsapp-mcp`, the scratch folder, which is not
removed with the extension.

#### Check it

Call `whatsapp_status`. It says `readable` when macOS lets the server open WhatsApp's database;
`ACCESS DENIED` means Full Disk Access is missing (see [Permissions](#permissions)) and `NOT
FOUND` means the file is not there — open WhatsApp for Mac at least once. For a video's sound, install `ffmpeg` (see [Transcription](#transcription)).

## Known limits

- **No LID→phone-number mapping exists in the chat database.** A `…@lid` sender this server
  cannot name stays a LID there; `whatsapp_lookup_lid` may find a pairing elsewhere, or nothing.
- **A transaction WhatsApp has not committed yet is not visible.** Reads go through the
  write-ahead log, so everything committed is; every answer from a database other than the
  chat store says when it was read.
- **`whatsapp_query_db` cannot use SQLite's own virtual tables or table-valued functions** — `dbstat`,
  `json_each`, `pragma_*` and the like — because they are not tables the database declares.
  `whatsapp_get_db_schema` shows structure, and a recursive CTE still works.
- **Transcripts can be wrong**, and are labelled automatic. Basque and Catalan are refused.
- **Status updates have no tool**, because their database's structure could not be verified.
- **No disappearing-message setting is exposed**, because none exists in WhatsApp's local
  storage to expose.
- **A message deleted for everyone cannot be recovered.** Its text and the row it replaced
  are both gone, not merely hidden.
- **Delivery/read status is a raw number.** No code has been confirmed against WhatsApp's own
  UI, so none is translated to a word.
- **A media path is only ever reported when the file is genuinely still on this Mac.**
  WhatsApp keeps the database row long after evicting old files; an absent path means the
  file is gone, not that the message is.
- **Group membership is not a live snapshot.** A member who has left most likely still
  appears, marked inactive — the schema does not say exactly what "inactive" means beyond
  that flag, and this server does not guess further.
- **Some group events carry no subject.** WhatsApp's own schema does not always record who or
  what an event was about, and no correlation is attempted to recover one that is not there.

## Development

```bash
swift build
swift test
```

The suite runs against an in-memory fake store, fixture SQLite databases, or files generated by
the test itself (a gradient, a hand-written PDF, a one-second clip) —
invented, never a copy of anything real. Three things are not that, and say so: a test runs the real `ffmpeg` when Homebrew's is installed
(and is skipped otherwise); one runs macOS's real recogniser on speech synthesised by `say`, off
unless `WHATSAPP_MCP_SPEECH_TESTS=1`; and the `ServerLifecycle` suite starts the built debug
binary and stops it with real signals, off unless `WHATSAPP_MCP_E2E=1` (run `swift build` first;
it needs the en-US speech model). See `CLAUDE.md`, whose
hard rule at the top is what makes that non-negotiable.

Manual verification against a real WhatsApp database is the owner's job, and is done on a
copy: put a copy of `ChatStorage.sqlite` together with its `-wal` and `-shm` files (and, for
attachments, the files it names under `Message/`) in a temporary directory and start the
server with `--database <that copy>` and `--scratch-directory <another temporary directory>`,
so neither the live container nor the real scratch folder is touched. Delete both afterwards.

## Licence

MIT.
