# Domain: running `gam`

**One line:** `GamEngine.GamRunner` runs the vendored `gam` as a child process with an explicit argv,
an allowlisted environment, a timeout, and capped output capture.

**Owns invariant(s):** #1 (argv-only), #9 (bounded output). **Enforcement home:**
`Packages/GamKit/Tests/GamEngineTests/RunnerTests.swift`.

## Files
- `Packages/GamKit/Sources/GamEngine/GamRunner.swift`:
  - **`posix_spawn`, not Foundation's `Process`** (PR #2 review). `Process` passes arguments through
    the file-system representation, which decomposes "é" into "e" + U+0301 (171 golden-argv elements
    changed under it) and aborts the app on a NUL. Here arguments and environment go out as their
    exact UTF-8 bytes; a NUL throws `invalidArgument`.
  - The child inherits only stdin (`/dev/null`), stdout and stderr (`POSIX_SPAWN_CLOEXEC_DEFAULT`), with
    signal dispositions and mask reset. A command with `input` (`GamRead`/`GamWrite`, `package` only: roadmap 5.4's
    `file -` and `csv -`) gets a pipe instead, written on its own thread and closed; `F_SETNOSIGPIPE` makes a child that
    exits early an `EPIPE`, never a SIGPIPE. The input is never shown, logged or audited.
  - A thread drains each pipe with `read(2)` into a `CappedBuffer` (8 MiB per stream). A thread
    `waitpid`s: an exit gives its code, a signal its number.
  - gam leads a process group of its own (`POSIX_SPAWN_SETPGROUP`), and every cut-off signal goes to
    the whole group (`signalGroup`): GAM's `csv`, `batch` and auto-batch fork workers that each load the credentials.
    When gam exits, anything left in its group is killed before gam is reaped (failure-log 2026-11-28, GamGUI #197).
  - A timeout sends SIGTERM, then SIGKILL after 5 s, and throws `timedOut`.
  - `children` tracks every live `gam` for `stopAll()` at quit.
- `GamEnvironment.swift` — `allowlist` (GamGUI's `ENV_ALLOWLIST`, exact names) and `mockOnly` (debug
  builds only); `GAMCFGDIR` and `GAM_NO_UPDATE_CHECK=1` are set by the runner, never inherited.
- `GamBinary.swift` — the bundled `gam7/gam`, whatever the environment says. `SWIFTGAMGUI_GAM_BINARY` reaches only
  the debug demo and spikes, through `AppServices.mockGam`, which holds it to the mock script (failure-log 2026-11-18).
- `GamVersion.swift` — the pin, rewritten by `scripts/bump_gam.py`.
- `scripts/gam_oracle.py` — what the vendored build itself does, asked by `gen_fixtures.py`: its exit-code
  table, its CSV settings and writer, and its signature functions. GAM is frozen with its own Python, and its
  bytecode loads only there: 7.48.26 is 3.15's, ahead of GamGUI's 3.14 virtualenv, whose dependencies have no
  3.15 builds yet. So the oracle is standard-library only and runs under `python3.X` for the build's 3.X (on
  the PATH, or `--gam-python`), answering in JSON, while the rest of the generator stays on GamGUI's Python.
  Its checks read what the build does, not how a compiler stores it (3.15 loads `True`/`None` without
  `co_consts`), and every CSV the generator writes must come out byte for byte the same from the build's
  Python before any fixture is written.
- **Bump to 7.48.28 (2026-10-16):** its `GamCommands.txt` is byte for byte 7.48.26's, so every cited line holds
  (diff the grammar on each bump: the docs and tests cite its line numbers). The build moved to Python 3.15.0, and
  this Mac's 3.15.0rc2 read its bytecode (the CSV check passed). 7.48.29 was skipped: GAM published it under the tag
  `20261015.233203` with no `v7.48.29` (GAM's build tags each draft by date and the rename was missed), which
  `bump_gam.py` and `fetch_gam.sh`'s `vX.Y.Z` TAG don't take. GAM's own update check reads that tag too, so its
  `version checkrc` lost the Version Check section (GAM issue #2010). Wait for GAM's tag rather than loosen the pin.
- **GamGUI's GAM pin doesn't hold this one back** (operator, 2026-10-17): the fixtures' `gam_version` is the build the
  oracle ran (`Vendor/gam7/VERSION`, as the catalog's is), which `FixtureTests` holds to `GamVersion.expected`; GamGUI
  only supplies the builders, named by `gamgui_commit`. Until 7.48.30 the generator stamped GamGUI's own
  `EXPECTED_GAM_VERSION`, so a bump waited for GamGUI's. A bump leaves `gamgui_commit` alone: `../gamgui` is shared
  and moves under other work (7.48.28's first run read it mid-bump), so run `bump_gam.py` with `--gamgui` set to a
  clone checked out at the commit the fixtures already name.
- **Bump to 7.48.34 (2026-10-24):** the first bump whose grammar moved: 8 lines added (three Additional Storage SKUs,
  `<TokenID>`, `<BrowserIDList>`, `<TokenIDList>`, and `addcsvdata … includecsvdatainjson` on three print commands), so
  every line from 313 on shifted by 2 to 8. 113 citations in 14 files were renumbered, each checked to name the same
  grammar text as before. Number-shaped values that aren't citations (timeouts, sizes, dates, `0600`, GAM's own
  `:NNNN` source lines) and a note dated to 7.48.22 were left alone. GAM's changelog for 7.48.31–.34 only adds options
  this app doesn't build. Find's dry run (`CommandKindTests.reviewedDryRuns`) was re-read through GitHub's
  v7.48.30...v7.48.34 compare: `_processMessagesThreads` and its `doit` check are untouched (the Gmail hunks are in
  `printShowMessagesThreads`, where an unknown error on one message is now a warning line). **The fixtures go stale
  between bumps:** they are generated only by a bump, so a mock change
  can break the next generation days later. A message Phishing added on 10-19 (`19a0c0ffee000007`) had no
  `message_headers` file, so GamGUI's recorded `from:` search over alice's mailbox stopped the generator. It now has
  one. `gam_output.json` also changed where the mock's answers grew since 10-17 (a forwarding read, that search): it
  records the mock, not GAM. After a mock change that adds data, re-run `gen_fixtures.py` then rather than at the bump.

- **Bump to 7.49.02 (2026-10-28):** attested and pinned by `bump_gam.py`, fixtures from the GamGUI clone at `2f35285`.
  GAM's notes: 7.49.00 moves Chrome browsers and their enrollment tokens to the Chrome Management API (this app reads
  Chrome profiles, unmoved; the Builder only browses the browser writes), 7.49.01 adds `max_to_xxx all` (Phishing always
  sends a count of 1 or more), 7.49.02 makes a bad request or a failed precondition on one message in `print messages` a
  warning line, as an unknown error was (Find reads it as unsure). `_processMessagesThreads`' `doit` check is unchanged
  (`CommandKindTests.reviewedDryRuns`). The catalog gained `info browsertoken`, a secret GamGUI's list doesn't name: kept
  browse-only (catalog-builder.md). The grammar moved from line 2244 on (+1 to +5): 140 citations in 8 files were
  renumbered, each checked to land on the text it names, and **about 60 had already been wrong**, most of them
  NativeArgvTests' and the runbooks' tables, left on 7.48.30's numbers by the last bump, and a few that never matched (5838
  for `password`, which is 5845 at 7.48.34). So a bump renumbers by the text a citation names, not by the shift alone; the
  dated plans in `docs/plans/` keep the numbers of their day. **Live (2026-10-28):** the operator's app connects to its
  domain on 7.49.02 (reconnect and access check). The rest of the acceptance pass, a read per area, is still to do.
- **Bump to 7.50.00 (2026-11-03):** attested and pinned by `bump_gam.py`, fixtures from the GamGUI clone at `2f35285`
  (`../gamgui` was itself mid-bump). GAM's notes: 7.49.03 adds `print devices deleteduplicates` (with `checkforduplicates`
  and `checkforapibug` as aliases) and exit code 68 (`DUPLICATE_ITEMS_DELETED_RC`). Despite the name, `doPrintCIDevices`
  only leaves a repeated device out of the output, warns, and sets 68: no delete call, so it isn't a keyword that
  changes things. Without it, the one change is a stop on a repeated page token; this app's `print devices query
  email:…` read never passes it. 7.49.04 fixes that option and speeds `print sheet`; 7.49.05 fixes a Drive copy option;
  7.50.00 adds `todrive_cellnumberformat` and `todrive_cellwrap` to `gam.cfg`. None reaches a builder. The reviewed dry
  run holds: the compare touches neither Gmail function (`CommandKindTests.reviewedDryRuns`). The grammar moved only past
  line 8996 (+12, Sheets) and within `print devices` (one line, no shift), and nothing here cites past 8330, so no citation
  moved. The fixtures also picked up the mock's admin account, added by #141 without regenerating them.
- **Bump to 7.51.00 (2026-11-10):** attested and pinned by `bump_gam.py`, fixtures from the GamGUI clone at `2f35285`.
  GAM now builds for macOS 27, and the pin takes that asset (`macos27.0-arm64`, the highest `macosNN`), which is what
  this Mac and CI's `xcode-27` run. GAM's notes: `move drivefile` takes `copy drivefile`'s sub-file filters
  (`movesubfiles`, `filenamematchpattern`, `filemimetype`, a modified-time range, `movesubfilesownedby`; any of them keeps
  the source folders), and `update events` takes `mapattendeedomain <old> <new>`. The source also compares versions as
  numbers in `version checkrc`, names a Homebrew install (only outside a frozen build, so `gam version` still says
  `pyinstaller`) and changes `todrive`'s Sheets formatting. None reaches a builder: the app runs neither command, and
  `mapattendeedomain` parses only under `update` (`_getCalendarEventAttribute`), so the reminder's `create event` is
  unchanged. The reviewed dry run holds: the compare's last hunk is ~9,600 lines before the Gmail functions. The grammar
  grew 14 lines (from line 1837 on, +1 to +14): 126 citations in 9 files were renumbered, a script checking each lands on
  the grammar line it named before. Five were already wrong and were renumbered by the text they name: `print tokens`
  (still 7.49's 9089, missed by the last bump's "nothing cites past 8330"), and the spans given for `<DriveFieldName>`,
  `print filelist`, `<CalendarListField>` and `USER_FIELDS_CHOICE_MAP`'s names. **The generator stopped on stale test
  data:** GamGUI at `2f35285` reads transfers for `leaver@example.com`, who isn't a user in the mock, and since #153 the
  mock ends that read as GAM does (`convertEmailAddressToUID` → `entityDoesNotExistExit`). GamGUI fixed its read in
  `7f8cf18` (carol@); `mock_outputs` reads carol@ too, and stops the generator once the fixtures name a GamGUI commit that
  has the fix. `gam_output.json` now records #153's no-transfer answer, the header `id` alone. The second stale-fixture stop
  (after 7.48.34's): the note there said to regenerate after a mock change that *adds* data, and #153 made the mock
  *refuse* one, so the `pre-commit` skill now says it for any mock change that changes an answer.
- **Bump to 7.52.01 (2026-11-12):** attested and pinned by `bump_gam.py`, fixtures from the GamGUI clone at `487be35`
  (7.52.00 was skipped: 7.52.01 followed it within a day). GAM's notes: `gam version update [quiet]` downloads the latest
  release, checks its SHA-256, and installs it over the running GAM. That must never run here: it would replace the
  pinned, attested build inside the app bundle. Nothing reaches it: the app runs only `version`, and the Builder's runnable
  `gam version` keeps only the line's required words (`catalog_reads.json`: argv `["version"]`), so `update` in its
  optional group is never offered. Bare `gam version` prints what it did before, and GAM's startup update check still
  only reports. The grammar changed only on that line (1394), so no citation moved. The reviewed dry run holds: the
  compare's last hunk, `doVersion`, is ~65,000 lines before the Gmail functions.

- **Bump to 7.52.03 (2026-11-14):** attested and pinned by `bump_gam.py`, fixtures from the GamGUI clone at `07c505d`
  (`catalog_reads.json` was the one fixture still naming `487be35`; its 515 reads are the same apart from line ids). GAM's
  notes: 7.52.02 adds `gam version update path <Path>` and `gam version install <Path> [quiet]`, which, like `update`,
  would replace the pinned GAM inside the app. The grammar now spreads `gam version` over five lines (1394-1398), and the
  catalog (first line only, as GamGUI's) reads it as bare `gam version`, so `theRunnableGamVersionCanNeverSelfUpdate`
  now holds that no catalog line offers update or install and that every slot value still builds `["version"]`; GamGUI's
  twin test will need the same change at its bump. Every line after 1394 moved by 4: 91 citations were renumbered by the
  text each names (seven were already stale and now name their text), checked by a second pass. 7.52.03 fixes a Drive
  upload in `show messages ... uploadattachments`. Not in the notes: report reads (`doReportUsageParameters`,
  `doReport`'s usage and activity paths) now take Google's `PERMISSION_DENIED` to `accessErrorExit`, as `FORBIDDEN`
  already went, and an activity read's auth error now prints Google's message; the mock's `report users` refusal is
  that path already, and its activity reports model no refusal. The reviewed dry run holds: the only Gmail hunk renames
  exceptions in `_showSaveAttachments`.
- **Bump to 7.52.04 (2026-11-19):** attested and pinned by `bump_gam.py`, fixtures from the GamGUI clone at `8f9e766`.
  The grammar is byte for byte 7.52.03's, so no citation moved. GAM's notes: `create drivefileacl` handles a 409
  Conflict. The source also catches Conflict in the other sharing writes (copy and move permissions, `todrive`
  shares), drops `teamDrivePermissionDetails` from `print`/`show drivefileacls` CSV rows, passes `adminaccess` to the
  file-name lookup, and fixes `info drivefileacl`'s count. Nothing here builds a sharing command or reads that column;
  the Builder's browse catalog shows those reads as GAM prints them. The reviewed dry run holds: the last hunk is
  `infoDriveFileACLs`, ~6,100 lines before the Gmail functions. **The roster fixtures churn on every generation:**
  GamGUI's roster code stamps each zip with the day it was written, so `roster.json` and `roster_mapped.json` change
  with each run; this bump's zips differ from 8f9e766's first generation only in their date fields (checked by
  blanking them).
- **Bump to 7.53.01 (2026-11-28):** attested and pinned by `bump_gam.py`, every fixture from the GamGUI clone at `83e5533`
  (GamGUI's own bump is its #201). GAM's notes: 7.53.00 replaces OpenSSL with BoringSSL and fetches the IAM Credentials
  discovery document without ADC; 7.53.01 fixes `enable apis`. The grammar gains only an optional `project <ProjectID>` on
  `create gcpserviceaccount|signjwtserviceaccount` and `enable apis`, neither run here. The reviewed dry run holds: 32 hunks,
  the last at line 13,719, ~62,000 lines before the Gmail functions. GamGUI's only commit at 7.53.01 includes its #200
  (connected apps and the calendar index in parallel), so this bump ports it too: `print_tokens` and `print_all_calendars`
  are gone from GamGUI, `parallel_print_tokens` and `parallel_print_calendars` are built (the second held by argv only: the
  calendar index isn't built here). `gen_fixtures.py`'s NOT_MODELLED drops `info_group_settings` (the mock reads it since
  4.4) and `print_all_calendars`. The TLS change reaches the bundle as one new binary; `check_app.sh` (CI) holds its
  signature, hardened runtime and GAM's three entitlements, and runs it as 7.53.01: this Mac's credential hook won't start
  anything inside a built app, so that check is CI's.
- **Bump to 7.56.00 (2026-12-09):** attested and pinned by `bump_gam.py`, every fixture from the GamGUI clone at
  `c4f4c3b` (GamGUI's own bump is its #210). GAM's notes: fixes to `sync` matching, `modify messages`' label IDs per
  mailbox, `transfer drive`'s orphan folder, and **an error for arguments wrapped in curly quotes**: `main()` refuses
  any argv element that opens with “ ” ‘ ’ and closes with one or never closes (`findCurlyQuotedArgument`), exit 2,
  before anything runs. The mock does the same and `aSmartQuotedArgumentIsRefusedFirst` holds it. A refused Alert
  Center read is now callGAPI's `403: permissionDenied`, exit 9 (was the "Alerts Service/App not enabled" warning, 73);
  the mock and `MockAuditRunTests` follow. The grammar grew a few lines (alerts `maxitems`, a `tagmanageraccounts`
  typo fixed): every catalog id from 1607 on moved by 1 to 37, renumbered by position (twelve first lines are shared,
  so text alone can't tell them apart) in the finder samples, `CommandFinderTests` and `DemoAudit`, and the grammar
  line citations by the text each names. The reviewed dry run holds: `_processMessagesThreads` now rebuilds the given
  label IDs per mailbox and `_getMessageSelectParameters` takes match patterns only for print/show; the doit check is
  unchanged.
- **Bump to 7.52.05 (2026-11-25):** attested and pinned by `bump_gam.py`, every fixture from the GamGUI clone at `63ef104`
  (GamGUI's own 7.52.05 bump is its #181). GAM's notes: `fields <DrivePermissionsFieldNameList>` on `create`, `update` and
  `info drivefileacl`; nothing here builds those. The reviewed dry run holds: the last source hunk is `_showAsset`'s, ~3,700
  lines before the Gmail functions. Catching up nine GamGUI merges brought: 17 builders and 11 curated commands not ported
  yet (`notPorted`, each with its PR), the `alias_refused` error kind (#189), GamGUI #174's read-builder rules (below) and
  three Spec shapes `gen_fixtures.py` now reads (`st.builds`, a filtered `sampled_from`, a `[class]{m,n}` `from_regex`).
  `build_command_catalog.py` keeps each entry's first line whatever GamGUI's parser joins (#132, not ported), so the
  catalog is the same from any GamGUI; until this bump it was built from an older clone for that reason.

## Failure history inherited from GamGUI
- The whole parent environment once reached GAM (`DYLD_*`, `PYTHON*`, `_PYI_*`) — GamGUI failure-log
  2026-09-23. Here both the parent and `extra` are filtered.
- A binary override honoured by the shipped app would hand the credentials to any binary — same entry. Here the
  debug build honoured it on the real-Keychain path until 2026-11-18; `WriteRouteTests` now allows one reader.
- 120 s killed a domain-wide sweep: callers pass `domainWideTimeout` (1 h) for `all users` calls.

## Builders
`GamCommands.swift` ports GamGUI's builders, each held to every case of `Tests/Fixtures/argv.json` by
`GoldenArgvTests`. `todrive_args` is ported (plan F4: `todriveArgs`, the words a read ends with to go to a Sheet, held as a
list of words; `exportToSheet` appends them to a read, a write of its own); GamGUI's builders this app doesn't have are listed
in `GoldenArgvTests.notPorted` with why (since the 38ea01b fixtures: #172's admin-token and shared-drive reads, #175's licenses).
- **The mock's `todrive`** (plan F4, `MockSheetExportTests`): only the tail the app sends (`todrive [tdtitle <t>] tdnobrowser
  true tdnoemail true`; GAM takes more, so the mock is the stricter), on a print or report read only. The read runs as a call of
  its own and its CSV is uploaded, never printed, as GAM 7.52.04's `writeCSVToDrive` does: the link on stdout and the read's
  exit code kept (a warning exit uploads all the same); a scope in `GAM_MOCK_STATE/dwd_missing` refuses the upload in GAM's
  words (Drive: 73, nothing made; Sheets: 73, the file made, no link), `drive_full` is "Drive Folder: root, Create Failed: …"
  (50, nothing made), `sheets_fail` "ERROR: User: <admin>, Drive File ID: <id>, Not Created: …" (50, the file made); each file
  made is a line in `GAM_MOCK_STATE/drive_files`. The admin is named in every upload line as GAM names it, its Directory primary
  address (an alias in the token is its account's primary; an address no account has is a usage error before anything runs,
  `invalidTodriveUserExit`). A refused token in a per-account print loop (print delegates, forward,
  forwardingaddresses, sendas) writes its titles, as GAM's soft error does, so exporting a missing account's read uploads a
  Sheet of headers. Not modelled: a result too large for a Sheet, Google's internal error on the create, Drive turned off for
  the admin, `forbidden`.
- **Each builder returns a `GamRead` or a `GamWrite`** (`GamCommand.swift`; design:
  `docs/plans/2026-10-09-write-path-options.md`, option A). 24 reads, 34 writes. Only GamKit can make
  one (the inits are GamEngine-internal), and a `GamWrite` carries its `WriteAction`, fixed by the
  builder, which is what a per-action rule (preview, confirm, "Just do it") will key on. Suspend and
  unsuspend are one builder but two actions; `CommandKindTests` holds every builder's action exactly.
  - `CommandKindTests` holds every `GamRead` to GamGUI's catalog verb rule (the first known verb in
    the first six tokens is a read verb), called with placeholder values so an operator value can't
    pass for a verb. `check serviceaccount` is the one reviewed exception: the rule has no verb for it.
  - A new builder picks its side; a new write adds its `WriteAction` case. `CommandKindTests` counts
    the builders in the source, so one the golden test doesn't cover fails.
- **Closed sets are types** (`GamChoices.swift`: `GroupRole`, `CalendarRole`, `ForwardAction`,
  `TransferPrivacy`, `MessageDetail`), so a builder can't be handed a value GAM doesn't know.
  `init(validating:)` ports GamGUI's validator for free-form text: Python's `strip().lower()` scalar
  by scalar (Python's whitespace set, not Foundation's), then a **byte** match. An empty transfer
  privacy is `nil` (none), and `MessageDetail(label:)` falls back to headers, as GamGUI does: the
  rules live in the types, so production callers get what the parity test proves.
- **What the golden test also holds:** each builder's defaults (the fixture's `defaults`, called
  with only the required arguments), that the adapter reads every argument of a case, and that a
  refusal is the builder's own `Invalid`.
- **The fixture's boundary cases** (section 4 of `gen_fixtures.py`) feed each validator case,
  Unicode whitespace, a combining accent, a Kelvin sign, a Cyrillic look-alike and unknowns: 142 of
  its 1,293 cases are refusals.
- An empty optional value is left out, as GamGUI's `if value:` does; Swift takes `""`, not `nil`.

## Fuzzing
`Fuzz/GamFuzz.swift` is a libFuzzer target over GamEngine's platform-free files (the output parsers,
`GamError` and its masking, the builders' argv-only rule, the closed-set validators), built by
`scripts/fuzz.sh` on Linux and run by CI's `fuzz` job in the digest-pinned Swift image. On a Mac, run it
through Docker (the command is in the script). `Fuzz/gam.dict` gives it GAM's keywords: without it,
300,000 runs never produced the word `signature`, and a redaction bug that skipped it went unfound.
- A new platform-free file the parsers need goes on the script's source list; one that imports Vault
  or Darwin can't.

## Authenticated runs
`AuthenticatedRunner` (phase 1, slice 2) runs `gam` as a domain: credentials from the Vault into a
per-call `EphemeralConfig`, then this runner, then the wipe. Details in [secrets.md](secrets.md).
- **Its public `run` takes only a `GamRead`.** Beneath it, `GamRunner.runRaw`, `EphemeralConfig.materialize`,
  `Vault.credentials(for:)`, `Vault.refresh`, `GamGUIKeychain.credentials(for:)` and `legacyRead`, the
  `SecretStore` protocol, `KeychainStore`'s methods and `Secret.bytes` are `package` (a `Secret` the app
  holds is opaque), so the app target can read the tenant but has
  no route to a write or to a secret: it picks a store and hands it to `Vault`. Writes arrive with ChangeCore's
  executor and ticket (slice 3).
- A credentialed read takes only the mock's variables as extra environment (debug builds pass them).
- `WriteRouteTests` scans the source for what access levels can't stop: only `GamRunner.swift` starts
  a process (any use of the `Process` type counts), only `GamCommands.swift` makes a command, only the
  two runners call `runRaw` or make a config directory (without one GAM falls back to `~/.gam`), the
  app never reinterprets memory (`unsafeBitCast` would forge a `GamRead`), and
  the app never imports GamKit `@testable`.
- The app's vault spike reads the Keychain through `Vault.spikeRead`/`spikeOAuth2`, compiled only in
  debug builds; they say which credentials were found, never their values.

## Failed runs
`GamError.swift` ports GamGUI's `core/gam/errors.py`: a failed run's kind (which drives the remediation
and whether a bulk loop stops), its kinds per line, the message, and GAM's output and argv with echoed
secrets masked. `GamErrorTests` holds it to `Tests/Fixtures/gam_errors.json`: GamGUI's own
`GAMError.from_run` over 1,958 stderrs.
- **The fixture's sources:**
  - GAM's known lines in case, indent and counter variants, and every pair of them
  - progress chatter and GAM's instructions
  - timeouts and missing-scope lines
  - echoed passwords in GAM's usage-error shapes
  - Unicode and boundary edges
  - 400 seeded random stderrs
- **No regex engine.** Python's `re.IGNORECASE` matches only four non-ASCII characters to ASCII
  letters (dotted and dotless I, the long s, the Kelvin sign), so each line is folded scalar for scalar
  and GamGUI's ASCII patterns are matched as plain predicates. `\w`, `\s`, `\d` and `splitlines` are
  Python's (`PythonText`), held to Python's tables over every code point it assigns.
- Each pattern's place in the order comes from a GamGUI failure-log entry, cited beside it: per-line
  classification (2026-09-23), per-user `invalid_grant` before the expired sign-in (2026-09-23), the
  credentials file before not-found (2026-09-23), 403 before not-found and the entity counter
  (2026-09-24), the service-account instructions (2026-10-01).
- **GAM's progress lines are not errors.** Every line GAM's progress printers write starts "Getting " or
  "Got <n> " (`gam/__init__.py:2681-2722`, on by default), and no error does. A per-entity line ("Getting Reports
  for all users", "Getting Group sales@… (1/3)") once read as an unknown failure that outranked the real one
  (failure-log 2026-10-13, "GAM's progress read as an error").
  - The mock prints the progress of `report users` and `deprovision` on stderr, as GAM does.
- **GAM's framing of a refused command is not an error either.** Before a usage error or an entity that
  doesn't exist, GAM echoes the command with the bad argument marked (`Command: gam … >>>x<<< …`, glclargs
  `CommandLineWithBadArgumentMarked`); after a usage error it prints where the syntax and the wiki are
  (`usageErrorExit`: "Help: Syntax in file …", "Help: Documentation is at …", from `gamlib.glmsgs`). Read as
  error lines, the echo outranked "User: x, Does not exist" (2026-10-13) and a usage error's message was the
  help line (2026-11-11). `GamError.isFraming` skips all three; GAM's other message starting "Command",
  "Command can not be nested.", is an error. The mock's `usage_error` prints both help lines, as GAM does. An
  echoed password never reaches the message; the scrub still masks it in `stderr`.
- Both were once deliberate breaks from GamGUI, generated by patching its readers in memory and held by a
  `gamgui` reading beside each case. GamGUI fixed both (2026-10-30/31), so since `487be35` the fixture is its own
  reading, and `gen_fixtures.py` refuses a GamGUI pin that still misreads either.
- `stdout` is kept for a caller that reads it (`check serviceaccount`'s table) and is never in the
  message, the description or a dump.
- **An `all users` command's exit code is the last user's.** GAM's `setSysExitRC` overwrites rather than keeps
  the worst, and its per-user notices set codes too (60 no match, 51 not performed, 73 a service off). So a
  domain-wide run is non-zero in the normal case and says nothing about the others. Read its per-user lines
  (Phishing's `MessageCopies`), or run one target per call where 0 means done ([phishing.md](phishing.md) P2,
  2026-10-19).
- **Fixed in PR #5's review:**
  - **Unicode version.** Swift has Unicode 17 and GamGUI's Python has 16, so a character added in 17
    is unassigned to Python. Read as a letter, it let an echoed password past the scrub.
    `PythonText.unicodeVersion` gates `\w` and `\d`, and the test now covers every code point.
  - **Speed.**
    - Masking was quadratic: 26 s for 4.5 MB, now 1.4 s.
    - The message is built once.
    - The credential-file rule is linear.
    - A 15 MB sweep classifies in 3.2 s (release); GAM's output is capped at 8 MiB.
    - Callers classify off the main actor.
  - **Coverage.** Fourteen pattern branches were reached only through lines an earlier rule caught;
    each now has a line of its own. Twenty-seven mutants all fail the suite.
- **Not wired in yet:** nothing throws it until the first screen runs GAM for data.

## Reading output
`GamOutput.swift` ports GamGUI's `core/gam/parser.py`: GAM's stdout as records, whether it printed one
JSON value, newline-delimited JSON, a `formatjson` CSV (a `JSON` column with key columns beside it)
or plain CSV. `GamOutputTests` holds it to `Tests/Fixtures/gam_output.json`: GamGUI's `parse_records`
over 600 inputs, its CSV read in GAM's dialect (below).
- **The fixture's sources:**
  - the strict mock's output for every read the app makes
  - GamGUI's property-test strategies (JSON shapes, plain and `formatjson` CSV, noise), drawn
    deterministically; the CSV draws are printed again by GAM's writer, and the generator checks they
    read back as each draw's own records
  - the inputs its failure log names (a cell past the csv module's limit, a bare CR, deep nesting,
    raw U+2028 in NDJSON, an empty header)
  - JSON's and CSV's own edges, GAM's escaping, and the escape edges CPython reads one way
- **GAM's CSV dialect.** GAM 7.48.22 writes every CSV with CPython 3.14's `csv` module in this
  dialect (`setDialect`, `gam/__init__.py:8830-8839`; stdout lines end in "\n"):
  - comma, double quote, quotes doubled, QUOTE_MINIMAL;
  - **a backslash escape character**: `csv_output_no_escape_char` is off by default, so every
    backslash in a value is doubled, and a value is quoted only for a comma, a quote, CR or LF.

  A JSON cell holding `\"` (any value with a quote) needs the escape character to read at all.
  Without it a `formatjson` row is dropped silently, a backslash comes back doubled and a newline in a
  value comes back as `\n` (failure-log 2026-10-10, "GAM's CSV escapes").
  - GamGUI read without it until its #67; the fixtures were generated with its reader patched in memory and kept
    its old records beside each case it read differently. Since `487be35` they're its own reading, and
    `gen_fixtures.py` refuses a pin whose reader drops GAM's escape.
  - **The mock prints GAM's bytes.** Each `formatjson` read it models (`print users`, `groups`,
    `group-members`, `domains`, `cros`) prints GAM's header and a row per record, through `gam_row`,
    one POSIX helper written to GAM's dialect. Each data file in `mock_gam/` holds one record per line
    in the form GAM prints it in the JSON cell (`json.dumps(…, ensure_ascii=False, sort_keys=True)`).
    `gen_fixtures.py` refuses a data line in any other form, and any of those reads whose bytes differ
    from Python's writer over the same records; `MockCSVTests` checks the same in Swift. Dana
    (`dana@example.com`) and IT's description hold a quote, a backslash, a comma, a newline, a tab,
    non-ASCII and an emoji.
  - **Refused as not modelled:** `print filelist`, `print resources`, `print calendars`, and calendar
    ACL and event reads. They printed NDJSON, which GAM never prints for them, and no screen reads them
    yet. The mock's comment cites each one's real shape in GAM's source.
  - **A GAM bump** re-runs the generator, which reads `setDialect`'s constants, the
    `csv_output_no_escape_char` default and the bundled Python (3.14) from the vendored build. It
    refuses to write anything if one moved, and it must run under the same Python minor version
    (macOS's `python3` 3.9 doesn't double a backslash).
- **`JSONValue`** reads as `json.loads`:
  - `NaN` and `Infinity` are accepted;
  - integers keep their digits;
  - the last duplicate key wins;
  - raw control characters are refused.

  JSON `null` is "not JSON" to GamGUI's `_try_json`, and so here. Integers past 4,300 digits are
  refused (Python's `int` limit), floats aren't.
  - **Objects are `JSONObject`:** keys distinct by exact text, as a Python dict's are. A Swift
    `Dictionary` merged "é" with "e" + U+0301 and dropped one (PR #7's review).
  - **Two deliberate differences:**
    - nesting past 128 is refused (Python's limit is its C stack; a debug build overflowed a 512 KiB
      thread at about 470);
    - a lone surrogate escape becomes U+FFFD.
- **`CSVReader`** is a literal port of CPython 3.14.6's `_csv.c` reader, state for state, in GAM's
  dialect over `newline=""` lines, with `DictReader`'s `restval` and its handling of duplicated
  headers.
  - The escape states are C's: an escaped CR or LF is data and doesn't end the record
    (`AFTER_ESCAPED_CRNL`); an escape at a line's or the input's end reads as "\n"; there is no escape
    after a closing quote (`"x"\y` reads `x\y`).
  - Held to CPython's own output for those edges (`csvReadsEscapesAsCPythonDoes`), and to GAM's writer
    by seeded round trips of rows and `formatjson` tables and by the fuzzer's `csvRoundTrip` target
    (seeded from `Fuzz/corpus`).
  - Each distinct column holds its last position's cell. That is computed once per column, not per
    header cell per row: an 80 KB CSV with a wide header of repeated names took 13 GB (now 43 MB).

## Users, groups, members
`Directory.swift` ports GamGUI's `GAMUser`, `GAMGroup` and `GroupMember` (`core/gam/models.py`). They
read GAM's varying keys (`primaryEmail` / `email` / `User`, `name.givenName` / `First Name`), flags given
as booleans, words or numbers, counts given as numbers or text (Python's `int()`: any script's digits,
underscores, a float truncated), and a Directory list's primary entry. `DirectoryTests` holds them to
`Tests/Fixtures/gam_models.json`: GamGUI's models over the mock's records and 250 seeded variants,
as JSON text read through `JSONValue`.
- **Text fields:** a scalar reads as Python's `str()` of it (`1.50` is "1.5", `1E2` "100.0", `null`
  "None"); a list or object where text belongs reads as empty.
- **`int()`:** strips `isspace()` characters except U+001C to U+001F.
- **Case:** `PythonText.upper` and `lower` keep Python's Unicode 16 mappings (Swift's 17 gives U+A7D3 an
  uppercase), checked over every code point.
- **Not `Equatable`, no record in a dump:** the models skip comparing or printing the whole record.
- **`id`:** a record without an address gets a one-off one.

The fixture generator keeps its Hypothesis draws stable in two ways:
- **An explicit `@seed`.** `derandomize` seeds from the function's digest, which moves with any edit to
  the generator.
- **No local constants.** Hypothesis also draws string constants it finds in local source, the
  generator's own included, so adding an unrelated string literal changed the cases.

## Not built yet
Write serialization (ChangeCore, phase 2). `check serviceaccount`'s own exits are handled in
`AccessCheck`.
