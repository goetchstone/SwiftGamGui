import Foundation
import Testing
@testable import GamEngine
import TestSupport

/// Invariant 3 for the typed builders: a `GamRead` is one GamGUI's catalog rule calls confidently
/// read-only, so a write mistyped as a read (which any caller could then run) fails here. The rule is
/// GamGUI's `core/catalog/parser.py`: the first known verb among the first six tokens decides.
@Suite("Command kinds")
struct CommandKindTests {
    /// GamGUI's `_READ`, `_DESTRUCTIVE` and `_LOW`, exported by `scripts/gen_fixtures.py` (invariant 11).
    static let verbSets: (read: Set<String>, destructive: Set<String>, low: Set<String>) = {
        let object = try! JSONSerialization.jsonObject(with: GoldenArgvTests.fixture) as! [String: Any]
        let constants = object["constants"] as! [String: Any]
        func set(_ key: String) -> Set<String> { Set(constants[key] as! [String]) }
        return (set("CATALOG_READ_VERBS"), set("CATALOG_DESTRUCTIVE_VERBS"), set("CATALOG_LOW_VERBS"))
    }()
    static var readVerbs: Set<String> { verbSets.read }

    /// Reads GamGUI's verb rule can't place, each reviewed. Nothing else may be added without the same.
    static let reviewedReads: [String: String] = [
        // The catalog has `check serviceaccount` as uncertain: `check` isn't in the verb sets. It only
        // reports whether delegation is authorized; GamGUI's Setup runs it as its read-only verify.
        "check_svcacct": "verifies domain-wide delegation; changes nothing",
    ]

    /// GAM's dry runs: a destructive verb that, without `doit`, GAM's source runs as a read (it lists and counts, and
    /// returns before any change). Each reviewed against the pinned version's source; nothing else may be added
    /// without the same.
    static let reviewedDryRuns: [String: (gam: String, why: String)] = [
        // 7.49.02: from v7.48.34, _processMessagesThreads only renames its error map (_GMAIL_PROCESS_ERROR_REASON_TO_MESSAGE_MAP);
        // the doit check and the listing are untouched. printShowMessagesThreads now also makes a bad request or a failed
        // precondition on one message a warning line, as unknownError already was, which Find reads as unsure.
        // 7.50.00: v7.49.02...v7.50.00 touches neither function (its last hunk is infoPrintShowSheets, ~1,800 lines before).
        // 7.51.00: v7.50.00...v7.51.00 touches neither function (its last hunk is in move drivefile, ~9,600 lines before).
        // 7.52.01: v7.51.00...v7.52.01 touches neither function (its last hunk is doVersion's, ~65,000 lines before).
        // 7.52.03: v7.52.01...v7.52.03's only Gmail hunk renames exceptions in _showSaveAttachments' Drive upload; neither
        // function is touched.
        // 7.52.04: v7.52.03...v7.52.04 touches neither function (its last hunk is infoDriveFileACLs', ~6,100 lines before).
        // 7.52.05: v7.52.04...v7.52.05 touches neither function (its last hunk is _showAsset's, ~3,700 lines before).
        // 7.53.01: v7.52.05...v7.53.01 touches neither function (32 hunks, the last at line 13,719, ~62,000 lines before).
        // 7.56.00: v7.53.01...v7.56.00 rebuilds the given label IDs per mailbox in _processMessagesThreads (modify/spam), and
        // _getMessageSelectParameters takes labelmatchpattern/sendermatchpattern only for print/show; the listing, the
        // maxtoprocess check and the doit check before any trash call are unchanged.
        "find_message_copies": ("7.56.00","trash messages without doit: _processMessagesThreads lists and counts, then "
            + "continues past every user before a trash call"),
    ]

    /// An element GAM reads as the `doit` keyword (getArgument: lowercased, underscores dropped).
    static func isDoit(_ element: String) -> Bool {
        PythonText.lower(element).unicodeScalars.filter { $0 != "_" }.elementsEqual("doit".unicodeScalars)
    }

    /// Arguments drawn from a closed set: they keep the fixture's valid value.
    static let closedArguments: Set = ["role", "privacy", "action", "detail", "application", "chrome", "admin", "states"]

    /// Reads this app builds that GamGUI has no builder for (so `argv.json` holds no case): each held to the read-only rule
    /// here, its argv in `NativeArgvTests`, its mock in the domain's mock tests, and listed as a deviation in its runbook.
    /// None since GamGUI #125 gave the calendar's data-owner read a builder (`print_calendar_data_owner`).
    static let appOnlyReads: [String: GamRead] = [:]

    /// GamGUI builders that reach a Swift builder another one also reaches, so the source has one builder fewer for each.
    static let sharedBuilders: [String: String] = [
        "search_scheduled": "searchMessages, as search_messages, for in:scheduled",
    ]

    /// GamGUI builders that make no command, only words a command ends with: neither a read nor a write, so no builder in the
    /// source returns one. Held by `GoldenArgvTests` as a list of words.
    static let tails: [String: String] = [
        "todrive_args": "the words a read ends with to go to a Sheet: exportToSheet appends them (plan F4)",
    ]

    /// Writes made from a read and a tail rather than from operator values, so no GamGUI builder of their own: each held where
    /// named. Its own `-> GamWrite` in the source, and no case in `argv.json`.
    static let composedWrites: [String: String] = [
        "exportToSheet": "a read's argv, then todrive_args (GamGUI's export_to_sheet): SheetExportTests",
    ]

    /// The first known verb in `argv`, GamGUI's way, or nil when none is known (uncertain), after the words that come before a
    /// command (`withoutPrefixes`).
    static func verb(_ argv: [String]) -> String? {
        withoutPrefixes(argv).prefix(6).first { verbSets.read.contains($0) || verbSets.destructive.contains($0) || verbSets.low.contains($0) }
    }

    /// The command after GamCommands.txt's `<Config>` (`config (<VariableName> <Value>)*`, here only `num_threads`) and
    /// `<Redirect>` (`redirect csv <FileName> multiprocess`), in that order, and a `csv - [<options>] gam` loop's head (GamGUI
    /// #198's `_without_prefixes`, which holds the first two to the grammar; the loop runs the command after `gam` a row).
    static func withoutPrefixes(_ argv: [String]) -> [String] {
        var rest = argv[...]
        if rest.first == "config" {
            rest = rest.dropFirst()
            while rest.first == "num_threads", rest.count > 1 { rest = rest.dropFirst(2) }
        }
        if Array(rest.prefix(2)) == ["redirect", "csv"], rest.dropFirst(3).first == "multiprocess" { rest = rest.dropFirst(4) }
        if rest.first == "csv", let gam = rest.firstIndex(of: "gam") { rest = rest[(gam + 1)...] }
        return Array(rest)
    }

    /// Each builder called once with placeholder values (`<email>`), so no operator value can be
    /// mistaken for a verb: the verb comes from the builder's own tokens. A builder that checks its value (a device
    /// user's name, one address, a calendar ID) refuses a placeholder, so it keeps the fixture's valid one, none a verb.
    static let builtOnce = Result { try buildAll() }
    func commands() throws -> [(name: String, command: any GamCommand)] { try Self.builtOnce.get() }

    static func buildAll() throws -> [(name: String, command: any GamCommand)] {
        let document = GoldenArgvTests().document
        return try GoldenArgvTests.implemented.keys.sorted().map { name in
            let item = try #require(document.cases.first { $0.builder == name && $0.argv != nil }, "\(name) has no case")
            var kwargs: [String: GoldenArgvTests.Value] = [:]
            for (key, value) in item.kwargs {
                switch value {
                case .string where !closedArguments.contains(key): kwargs[key] = .string("<\(key)>")
                case .strings where !closedArguments.contains(key): kwargs[key] = .strings(["<\(key)>"])
                default: kwargs[key] = value
                }
            }
            let build = GoldenArgvTests.implemented[name]!
            do { return (name, try build(GoldenArgvTests.Args(kwargs))) } catch is GamCommands.Invalid {
                return (name, try build(GoldenArgvTests.Args(item.kwargs)))
            }
        }
    }

    @Test func everyReadIsConfidentlyReadOnly() throws {
        var reads = 0
        for (name, command) in try commands() where command is GamRead {
            reads += 1
            if Self.reviewedReads[name] != nil {
                #expect(Self.verb(command.argv) == nil, "\(name) now has a known verb: drop its review")
                continue
            }
            if let review = Self.reviewedDryRuns[name] {
                // A GAM bump re-reads the source: the dry run is a read only as long as GAM's `doit` check stands.
                #expect(review.gam == GamVersion.expected, "\(name) was reviewed at GAM \(review.gam): read GAM's source again")
                #expect(Self.verb(command.argv).map(Self.verbSets.destructive.contains) == true, "\(name) isn't a dry run: drop its review")
                #expect(!command.argv.contains(where: Self.isDoit), "\(name) carries doit: it would change the tenant")
                continue
            }
            let verb = Self.verb(command.argv)
            #expect(verb.map(Self.readVerbs.contains) == true, "\(name) is a GamRead but its verb is \(verb ?? "unknown")")
        }
        #expect(reads == 58 + Self.sharedBuilders.count, "the shared builder is a read")
        for (name, read) in Self.appOnlyReads {
            let verb = Self.verb(read.argv)
            #expect(verb.map(Self.readVerbs.contains) == true, "\(name) is a GamRead but its verb is \(verb ?? "unknown")")
            #expect(!read.argv.contains(where: Self.isDoit), "\(name) carries doit")
        }
    }

    /// A read that carried `doit` would run a dry run's change for any caller, with no preview and no audit.
    @Test func noReadCarriesDoit() throws {
        for (name, command) in try commands() where command is GamRead {
            #expect(!command.argv.contains(where: Self.isDoit), "\(name) carries doit")
        }
        #expect(Self.isDoit("DO_IT") && Self.isDoit("doit") && !Self.isDoit("doit:") && !Self.isDoit("rfc822msgid:doit"))
    }

    /// A read that carried `todrive` in any spelling GAM reads would make a Sheet, under GAM's own defaults, with no preview or
    /// record (plan F4's review): no read builder may emit one, an app-only read included. The runner refuses one too.
    @Test func noReadCarriesTodrive() throws {
        for (name, command) in try commands() where command is GamRead {
            #expect(!GamCommands.carriesToDrive(command.argv), "\(name) carries todrive")
        }
        for (name, read) in Self.appOnlyReads { #expect(!GamCommands.carriesToDrive(read.argv), "\(name) carries todrive") }
        #expect(GamCommands.carriesToDrive(["print", "users", "TO_DRIVE"]) && !GamCommands.carriesToDrive(["print", "users", "todrive:"]))
    }

    @Test func noWriteHasAReadVerb() throws {
        var writes = 0
        for (name, command) in try commands() where command is GamWrite {
            writes += 1
            let verb = Self.verb(command.argv)
            #expect(!(verb.map(Self.readVerbs.contains) ?? false), "\(name) is a GamWrite but reads (\(verb ?? ""))")
        }
        #expect(writes == 71)
    }

    @Test func theVerbSetsAreGamGUIs() {
        #expect(Self.verbSets.read.contains("print") && Self.verbSets.destructive.contains("delete")
                && Self.verbSets.low.contains("create"))
        #expect(Self.verbSets.read.isDisjoint(with: Self.verbSets.destructive.union(Self.verbSets.low)))
    }

    /// Each write builder's action, by GamGUI's builder name. Exact: a swapped pair (a delete tagged as
    /// an undelete) would let a per-action rule allow the wrong write.
    static let actions: [String: WriteAction] = [
        "create_user": .createUser, "update_organization": .updateOrganization,
        "add_drive_member": .addDriveMember, "set_drive_member_role": .setDriveMemberRole, "remove_drive_member": .removeDriveMember,
        "update_group_settings": .updateGroupSettings,
        "add_license": .addLicense, "swap_license": .swapLicense, "remove_license": .removeLicense,
        "rename_user": .renameUser, "delete_group": .deleteGroup, "create_admin": .createAdmin,
        "move_folder_to_shared_drive": .moveFolderToSharedDrive, "copy_rest_of_folder_to_shared_drive": .copyFolderToSharedDrive,
        "create_shared_drive": .createSharedDrive, "rename_shared_drive": .renameSharedDrive,
        "add_calendar_acl": .addCalendarACL, "add_calendar_acl_cal": .addCalendarACL,
        "delete_calendar_acl": .deleteCalendarACL, "delete_calendar_acl_cal": .deleteCalendarACL,
        "subscribe_calendar": .subscribeCalendar, "remove_calendar": .removeCalendar, "delete_event": .deleteEvent,
        "reset_password": .resetPassword, "signout_user": .signOutUser, "deprovision_user": .deprovisionUser,
        "create_datatransfer": .createDataTransfer, "remove_all_calendar_acls": .removeAllCalendarACLs,
        "add_calendar_event": .addCalendarEvent, "delete_user": .deleteUser, "undelete_user": .undeleteUser,
        "create_tasklist": .createTaskList, "create_task": .createTask, "send_email": .sendEmail,
        "set_signature": .setSignature, "add_delegate": .addDelegate, "remove_delegate": .removeDelegate,
        "set_vacation": .setVacation, "vacation_off": .vacationOff,
        "add_forwarding_address": .addForwardingAddress, "set_forward": .setForward, "forward_off": .forwardOff,
        "create_user_alias": .createUserAlias, "delete_alias": .deleteAlias,
        "create_group": .createGroup, "add_group_member": .addGroupMember, "remove_group_member": .removeGroupMember,
        "clear_recovery": .clearRecovery, "hide_from_directory": .hideFromDirectory,
        "transfer_calendar_ownership": .transferCalendarOwnership, "delete_filters": .deleteFilters,
        "imap_off": .imapOff, "pop_off": .popOff, "delete_send_as": .deleteSendAs, "block_device_user": .blockDeviceUser, "delete_device_user": .deleteDeviceUser, "delete_messages": .deleteMessages, "trash_message": .trashMessage,
        "trash_messages": .trashMessage,
        "set_password": .setPassword, "update_phones": .updatePhones, "set_signatures_csv": .setSignaturesFast, "update_profile": .updateProfile, "set_archived": .archiveUser, "move_alias": .moveAlias, "delete_admin_role": .deleteAdminRole,
        "move_user_to_org_unit": .moveOrgUnit, "create_org_unit": .createOrgUnit, "rename_org_unit": .renameOrgUnit, "delete_org_unit": .deleteOrgUnit,
    ]

    @Test func everyWriteNamesExactlyItsOwnAction() throws {
        var named: Set<WriteAction> = []
        for (name, command) in try commands() {
            guard let write = command as? GamWrite, name != "set_suspended" else { continue }
            #expect(write.action == Self.actions[name], "\(name) is tagged \(write.action)")
            named.insert(write.action)
        }
        #expect(Set(Self.actions.keys) == Set(try commands().filter { $0.command is GamWrite }.map(\.name)).subtracting(["set_suspended"]))
        // Suspend and unsuspend are one GamGUI builder but different writes.
        #expect(GamCommands.setSuspended(email: "a@example.com", suspended: true).action == .suspendUser)
        #expect(GamCommands.setSuspended(email: "a@example.com", suspended: false).action == .unsuspendUser)
        // The export to a Sheet is a read's argv and todrive_args (`composedWrites`), held by SheetExportTests.
        #expect(named.union([.suspendUser, .unsuspendUser, .exportToSheet]) == Set(WriteAction.allCases))
    }

    /// Every builder in the source is one this suite (and the golden test) checks: a Swift-only builder
    /// returning `GamRead` would otherwise skip the read-only rule.
    @Test func everyBuilderInTheSourceIsChecked() throws {
        let source = try String(contentsOf: Fixtures.repoRoot.appending(path: "Packages/GamKit/Sources/GamEngine/GamCommands.swift"),
                                encoding: .utf8)
        let reads = source.matches(of: /-> GamRead\b/).count, writes = source.matches(of: /-> GamWrite\b/).count
        let mints = source.matches(of: /\bGam(Read|Write)\(/).count
        #expect(reads == 59 && writes == 72, "a builder was added or removed: hold it here and in GoldenArgvTests (or appOnlyReads)")
        #expect(mints == reads + writes, "one builder per command made")
        // `catalogRead`, the Builder's door, is held over every catalog command instead (`CommandCatalogTests`: GamGUI's argv,
        // and every runnable one's first known verb a read verb).
        #expect(source.contains("public static func catalogRead(_ command: CommandCatalog.Command"))
        #expect(try commands().count == reads + writes - 1 + Self.sharedBuilders.count - Self.appOnlyReads.count + Self.tails.count
                - Self.composedWrites.count)
        for name in Self.composedWrites.keys { #expect(source.contains("public static func \(name)(")) }
        #expect(try commands().filter { !($0.command is GamRead) && !($0.command is GamWrite) }.map(\.name).sorted()
                == Self.tails.keys.sorted())
        #expect(Set(Self.sharedBuilders.keys).isSubset(of: GoldenArgvTests.implemented.keys))
    }
}
