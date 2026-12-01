/// GamGUI's curated Builder commands (`core/catalog/catalog.py::_curated`): typed fields and the builder GamGUI's calls, held to it
/// by `Tests/Fixtures/catalog_curated.json` (`CuratedCommandTests`): the same fields, and the same argv from the same values. A read
/// runs from the Builder as a promoted one does; a write is only ever a `GamWrite`, which runs through ChangeCore's preview and
/// confirm (`BuilderChanges`), never from here.
///
/// GamGUI's newer ones (shared drives, org units, rename a user, delete a group, an admin role) aren't here yet
/// (`CuratedCommandTests.notPorted`). Neither app's Builder sets a signature or deletes an account: Signatures and Users do,
/// with the checks those need (GamGUI #149, #166). Deliberate differences from GamGUI's form
/// (`routes/builder.py::_assemble`), each where GAM would otherwise do something the operator didn't type: a person, group or
/// address field must hold one address GAM acts on as given (`GamCommands.isOneAddress`: GAM reads a bare name, `oauthuser` or a
/// list as someone else, and rewrites `uid:a@b` or `Name <a@b>` to `a@b`, so a refusal comparing addresses would miss it); an
/// undeleted account may be named `uid:<digits>` instead, GAM's own remedy when deleted accounts share an address; an empty
/// choice is its default (the form's picker starts there); a choice GamGUI doesn't list is refused; and a search doesn't show
/// message bodies (`notYet`), as the Builder's other sensitive reads aren't run: the operator's choice, until asked.
/// GamGUI's `ROW_ACTIONS`: the curated commands an address in a read's result offers (2.10's sweep). `field` is the one the address
/// fills; `forGroup` splits the menu, since an address may be a user's or a group's and the operator picks which it is. Each only
/// opens its command with the address filled in: a change is still previewed and confirmed there.
public struct RowAction: Sendable, Equatable {
    public let command: String
    public let label: String
    public let field: String
    public let forGroup: Bool

    public static let all: [RowAction] = [
        RowAction(command: "build.print_delegates", label: "Delegates", field: "email", forGroup: false),
        RowAction(command: "build.print_forwarding", label: "Forwarding", field: "email", forGroup: false),
        RowAction(command: "build.set_vacation", label: "Set vacation", field: "email", forGroup: false),
        RowAction(command: "build.set_organization", label: "Title / dept", field: "email", forGroup: false),
        RowAction(command: "build.reset_password", label: "Reset password", field: "email", forGroup: false),
        RowAction(command: "build.suspend_user", label: "Suspend", field: "email", forGroup: false),
        RowAction(command: "build.add_group_member", label: "Add a member", field: "group", forGroup: true),
        RowAction(command: "build.remove_group_member", label: "Remove a member", field: "group", forGroup: true),
    ]
}

public struct CuratedCommand: Sendable, Identifiable {
    /// One field of the command's form (GamGUI's `CommandSlot`).
    public struct Field: Sendable, Hashable, Identifiable {
        /// GamGUI's `SlotKind`.
        public enum Kind: String, Sendable, Hashable {
            /// The person the command is about.
            case targetUser = "target_user"
            case user, group, email, text, choice

            /// A person, a group or a typed address: one email address.
            public var isAddress: Bool { self != .text && self != .choice }
            /// A person or a group, whose address names what the change is for.
            var isSomeone: Bool { self == .targetUser || self == .user || self == .group }
        }

        public let key: String
        public let label: String
        public let kind: Kind
        public let required: Bool
        /// A choice's values, in GamGUI's order.
        public let choices: [String]
        public let defaultValue: String
        public let placeholder: String
        /// Words a text field offers to insert (GamGUI's click-to-insert chips), and a line about them.
        public let hints: [String]
        public let hintNote: String
        /// An account may be named by its unique ID (`uid:<digits>`) as well as its address (undelete only, not GamGUI's).
        public let takesUniqueID: Bool
        public var id: String { key }
    }

    /// What a command's values make: a read the Builder runs, or a write only ChangeCore runs.
    public enum Built: Sendable {
        case read(GamRead)
        case write(GamWrite)
    }

    public let id: String
    public let category: String
    public let subcategory: String
    public let name: String
    /// GamGUI's line for it, as the Builder shows it.
    public let syntax: String
    public let description: String
    /// GamGUI's, raised to ChangeCore's floor for its write (`WriteAction.minimumRisk`): a random password reset and an alias
    /// removed are destructive here, as on every other screen (`CuratedCommandTests` holds both halves).
    public let risk: CommandCatalog.Risk
    public let fields: [Field]
    /// GamGUI's `build` lambda, given each value as the form leaves it (trimmed, a choice's default for an empty one).
    let build: @Sendable (_ value: (String) -> String) throws -> Built

    /// The short grouping the list is shown in, as a catalog command's.
    public var area: String { CommandCatalog.area(of: category) }
    public var reads: Bool { risk == .read }

    /// The command `values` (by field key) make, refused in words when one is missing or isn't what the field takes.
    public func built(_ values: [String: String]) throws(GamCommands.Invalid) -> Built {
        let value = formValue(values)
        for field in fields {
            let text = value(field.key)
            if field.required, text.isEmpty { throw .argument("Fill in \(field.label)") }
            if field.kind.isAddress, !text.isEmpty, !GamCommands.isOneAddress(text), !(field.takesUniqueID && Self.isUniqueID(text)) {
                throw .argument("“\(text)” isn't one plain email address: enter the full address for \(field.label), like name@example.com"
                    + (field.takesUniqueID ? ", or the account's uid:<number>" : ""))
            }
            if field.kind == .choice, !field.choices.contains(text) {
                throw .argument("\(field.label) can't be “\(text)”: pick one of " + field.choices.joined(separator: ", "))
            }
            if let why = Self.notYet[id]?[field.key]?[text] { throw .argument(why) }
        }
        do {
            return try build(value)
        } catch let invalid as GamCommands.Invalid {
            throw invalid
        } catch {
            throw .argument(String(describing: error))
        }
    }

    /// Whom the change is for, as the guard and the audit name it: GamGUI's first person or group given (`_assemble`), else (a
    /// difference, so a new group or an undeleted account is named) the first address, else GamGUI's "(command)".
    public func target(_ values: [String: String]) -> String {
        let value = formValue(values)
        let named = fields.filter(\.kind.isSomeone) + fields.filter { $0.kind == .email }
        return named.lazy.map { value($0.key) }.first { !$0.isEmpty } ?? "(command)"
    }

    /// `uid:` and an account's unique ID, digits only, as GAM's `convertUIDtoEmailAddress` takes it.
    static func isUniqueID(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count > 4, String(String.UnicodeScalarView(scalars[..<4])) == "uid:" else { return false }
        return scalars[4...].allSatisfy { ("0"..."9").contains($0) }
    }

    /// A value as the form leaves it: trimmed as Python's `strip()`, and a choice left empty at its default.
    private func formValue(_ values: [String: String]) -> (String) -> String {
        let defaults = Dictionary(fields.filter { $0.kind == .choice }.map { ($0.key, $0.defaultValue) }, uniquingKeysWith: { a, _ in a })
        return { key in
            let text = PythonText.strip(values[key] ?? "")
            return text.isEmpty ? defaults[key] ?? "" : text
        }
    }
}

extension CuratedCommand {
    /// Choices GamGUI's form offers that don't run here yet, by command and field, and why.
    public static let notYet: [String: [String: [String: String]]] = [
        "build.search_messages": ["detail": [GamCommands.MessageDetail.headersAndBody.rawValue:
            "Message bodies aren't shown from here, as the Builder's other sensitive reads aren't run: pick Headers or Summary"]],
    ]

    /// GamGUI's curated commands, in its order, but for those not ported yet.
    public static let all: [CuratedCommand] = {
        let delegates = "Gmail - Delegates", forwarding = "Gmail - Forwarding", vacation = "Gmail - Vacation"
        // A folder's move into a shared drive and its copy step take the same three (roadmap 4.8).
        let folderFields = [person("email", "The folder's owner (a Manager of the drive)"),
                            field("folder_id", "Folder ID", .text, placeholder: "1AbC\u{2026} (the end of the folder's Drive address)"),
                            field("drive_id", "Shared drive ID", .text, placeholder: "0AB\u{2026}Uk9PVA (Shared drives lists each one's)")]
        return [
            CuratedCommand("build.add_delegate", "Users", delegates, "Add mailbox delegate", .change,
                           [person(), field("delegate", "Delegate", .email)],
                           "gam user <email> add delegate <delegate>",
                           "Let another person read and send mail from this user's mailbox.") { v in
                .write(GamCommands.addDelegate(email: v("email"), delegate: v("delegate")))
            },
            CuratedCommand("build.remove_delegate", "Users", delegates, "Remove mailbox delegate", .change,
                           [person(), field("delegate", "Delegate", .email)],
                           "gam user <email> delete delegate <delegate>",
                           "Revoke a delegate's access to this user's mailbox.") { v in
                .write(GamCommands.removeDelegate(email: v("email"), delegate: v("delegate")))
            },
            // Sent as the user page's form sends it: HTML built from the text, so its line breaks hold and a typed '<' or '&' is
            // text, not markup.
            CuratedCommand("build.set_vacation", "Users", vacation, "Set vacation auto-reply", .change,
                           [person(), field("subject", "Subject", .text), field("message", "Message", .text)],
                           "gam user <email> vacation on subject <s> message <m> html contactsonly false domainonly false "
                               + "start Started end NotSpecified",
                           "Turn on the user's vacation auto-responder with a subject and message, for every sender and no end date "
                               + "(GAM would otherwise keep any earlier restriction or date).") { v in
                .write(GamCommands.setVacation(email: v("email"), subject: v("subject"), message: HTMLText.autoreplyHTML(v("message")),
                                               html: true))
            },
            CuratedCommand("build.vacation_off", "Users", vacation, "Turn off vacation auto-reply", .change, [person()],
                           "gam user <email> vacation off", "Switch off the user's vacation auto-responder.") { v in
                .write(GamCommands.vacationOff(email: v("email")))
            },
            CuratedCommand("build.print_delegates", "Users", delegates, "List mailbox delegates", .read, [person()],
                           "gam user <email> print delegates", "Show everyone who has delegate access to this user's mailbox.") { v in
                .read(GamCommands.printDelegates(email: v("email")))
            },
            CuratedCommand("build.add_forwarding_address", "Users", forwarding, "Add a forwarding address", .change,
                           [person(), field("address", "Forward to", .email)],
                           "gam user <email> add forwardingaddress <address>",
                           "Register an address the user is allowed to forward mail to (does not enable forwarding).") { v in
                .write(GamCommands.addForwardingAddress(email: v("email"), address: v("address")))
            },
            CuratedCommand("build.set_forward", "Users", forwarding, "Turn on forwarding", .change,
                           [person(), field("address", "Forward to", .email),
                            field("action", "Keep original as", .choice, choices: GamCommands.ForwardAction.allCases.map(\.rawValue),
                                  default: GamCommands.ForwardAction.keep.rawValue)],
                           "gam user <email> forward on <action> <address>",
                           "Auto-forward the user's incoming mail to an address, choosing what to do with the original.") { v in
                .write(GamCommands.setForward(email: v("email"), address: v("address"),
                                              action: try GamCommands.ForwardAction(validating: v("action"))))
            },
            CuratedCommand("build.forward_off", "Users", forwarding, "Turn off forwarding", .change, [person()],
                           "gam user <email> forward off", "Stop auto-forwarding the user's incoming mail.") { v in
                .write(GamCommands.forwardOff(email: v("email")))
            },
            CuratedCommand("build.search_messages", "Users", "Gmail - Messages", "Search a mailbox", .read,
                           [person(),
                            field("query", "Gmail search", .text,
                                  placeholder: "rfc822msgid:<id>  ·  from:… after:2026/06/23 before:2026/06/24",
                                  hints: ["rfc822msgid:", "from:", "to:", "subject:", "after:2026/06/23", "before:2026/06/25",
                                          "newer_than:7d", "older_than:30d", "has:attachment", "is:unread", "in:anywhere", "label:"],
                                  hintNote: "Click a chip to insert it. Dates are YYYY/MM/DD; combine terms freely (any Gmail search "
                                      + "operator works). rfc822msgid: matches the Message-ID."),
                            field("detail", "Show", .choice, choices: GamCommands.MessageDetail.allCases.map(\.rawValue),
                                  default: GamCommands.MessageDetail.headers.rawValue)],
                           "gam user <email> print messages query <q> headers all",
                           "Find messages in a mailbox by Gmail search (Message-ID, sender, subject, date) and show their full headers "
                               + "— incl. Return-Path / Received, so an envelope or bounce sender is visible. Capped at 50 results; "
                               + "Spam & Trash included.") { v in
                .read(GamCommands.searchMessages(email: v("email"), query: v("query"), detail: GamCommands.MessageDetail(label: v("detail"))))
            },
            CuratedCommand("build.find_users", "Users", "Users - Search", "Find users", .read,
                           [field("query", "User search", .text,
                                  placeholder: "isSuspended=true · orgUnitPath=/Sales · isEnrolledIn2Sv=false",
                                  hints: ["isSuspended=true", "isAdmin=true", "isEnrolledIn2Sv=false", "orgUnitPath=/Sales",
                                          "orgUnitPath='/Sales/Field Reps'", "email:admin*", "givenName:Jan*", "orgTitle:Manager",
                                          "orgDepartment=Engineering", "manager='boss@example.com'"],
                                  hintNote: "field=value — '=' exact, ':' contains, ':prefix*' starts-with (givenName/familyName/email "
                                      + "only). Space-separate clauses to AND them; single-quote values with spaces. orgUnitPath is an "
                                      + "exact match (not recursive).")],
                           "gam print users query <QueryUser>",
                           "Search the directory for users by an Admin-SDK query — suspended, admins, by OU, 2-step status, department, "
                               + "manager, name…") { v in
                .read(GamCommands.printUsers(query: v("query")))
            },
            CuratedCommand("build.find_cros", "ChromeOS Devices", "Devices - Search", "Find Chromebooks", .read,
                           [field("query", "Device search", .text, placeholder: "status:provisioned · asset_id:… · user:…",
                                  hints: ["status:provisioned", "asset_id:1234", "user:\"tom sawyer\"", "location:seattle",
                                          "recent_user:user@example.com", "sync:2026-01-01..", "last_user_activity:2026-06-01..2026-06-30",
                                          "aue:2026-01-01..2026-12-31", "chrome_version:111", "public_model_name:\"Pixelbook Go\""],
                                  hintNote: "field:value (colon only — no =, <, >). Quote multi-word values. Dates are YYYY-MM-DD with "
                                      + "'..' ranges (sync:2026-01-01.. = on/after). Space-separate to AND. status: provisioned | "
                                      + "disabled | deprovisioned | managed.")],
                           "gam print cros query <QueryCrOS>",
                           "Search the managed ChromeOS fleet — by status, asset ID, assigned user, location, last-sync/AUE date, or "
                               + "model…") { v in
                .read(GamCommands.printCros(query: v("query")))
            },
            CuratedCommand("build.find_files", "Users", "Drive - Search", "Find a user's Drive files", .read,
                           [person(),
                            field("query", "Drive search", .text, placeholder: "'me' in owners and trashed=false",
                                  hints: ["'me' in owners", "name contains 'budget'", "fullText contains 'confidential'",
                                          "mimeType='application/vnd.google-apps.folder'", "trashed=false", "starred=true",
                                          "'user@example.com' in writers", "sharedWithMe=true", "modifiedTime > '2026-01-01T00:00:00'",
                                          "and", "or"],
                                  hintNote: "Drive query — single-quote string values; booleans (trashed/starred/sharedWithMe) are bare "
                                      + "true/false. Combine clauses with the and/or chips. Timestamps are RFC3339, quoted.")],
                           "gam user <email> print filelist query <QueryDriveFile>",
                           "Search a user's Drive by a Drive query — by name, type, owner, sharing, or modified date…") { v in
                .read(GamCommands.printFileList(email: v("email"), query: v("query")))
            },
            // Create and rename a shared drive (roadmap 5.1, GamGUI #189): low risk, each one call.
            CuratedCommand("build.create_shared_drive", "Shared Drives", "", "Create a shared drive", .change,
                           [person("email", "Created as (its first Manager)"), field("name", "Name", .text)],
                           "gam user <email> create shareddrive <name>",
                           "Create a shared drive as this person, who becomes its only Manager; add others on Shared drives. Google "
                           + "allows two drives with one name, so look there first. GAM prints the new drive's ID.") { v in
                .write(try GamCommands.createSharedDrive(email: v("email"), name: v("name")))
            },
            CuratedCommand("build.rename_shared_drive", "Shared Drives", "", "Rename a shared drive", .change,
                           [field("drive_id", "Shared drive ID", .text, placeholder: "0AB\u{2026}Uk9PVA (Shared drives lists each one's)"),
                            field("name", "New name", .text)],
                           "gam update shareddrive shareddriveid <drive ID> name <name>",
                           "Rename a shared drive, as the admin: no need to be a member of it. Its files and members stay as they are.") { v in
                .write(try GamCommands.renameSharedDrive(driveID: v("drive_id"), name: v("name")))
            },
            // A shared drive's files (roadmap 4.7, GamGUI #187), read as one of its members.
            CuratedCommand("build.shared_drive_files", "Shared Drives", "", "List a shared drive's files", .read,
                           [person("email", "A member of the drive"),
                            field("drive_id", "Shared drive ID", .text, placeholder: "0AB\u{2026}Uk9PVA (Shared drives lists each one's)")],
                           "gam user <email> print filelist select shareddriveid <SharedDriveID> showownedby any",
                           "Every file in a shared drive, read as one of its members: who changed each last and when. "
                           + "Someone who isn't a member gets Google's refusal.") { v in
                .read(try GamCommands.printSharedDriveFiles(email: v("email"), driveID: PythonText.strip(v("drive_id"))))
            },
            // Roadmap 4.8 (GamGUI #188): a folder of mixed ownership into a shared drive, two steps queued in that order. The
            // preview counts what the folder holds by owner and checks the person is a Manager of the drive (`BuilderChanges`).
            // Neither has a dry run, and a run that stops partway can't be undone.
            CuratedCommand("build.move_folder_to_shared_drive", "Shared Drives", "", "Move a folder into a shared drive", .destructive,
                           folderFields,
                           "gam user <email> move drivefile id:<FolderID> teamdriveparentid <SharedDriveID> retainsourcefolders "
                           + "duplicatefolders merge duplicatefiles skip",
                           "Step 1 of 2. Moves a folder's files into a shared drive, making its folders again there. Google won't move a "
                           + "file owned outside the domain, or one whose owner isn't a member of the drive, so those stay where they are, "
                           + "and the original folders stay to hold them: queue step 2 after this one to copy them. The person must own "
                           + "the folder and be a Manager of the drive.") { v in
                .write(try GamCommands.moveFolderToSharedDrive(email: v("email"), folderID: PythonText.strip(v("folder_id")),
                                                               driveID: PythonText.strip(v("drive_id"))))
            },
            CuratedCommand("build.copy_rest_of_folder_to_shared_drive", "Shared Drives", "", "Copy what didn't move into a shared drive",
                           .change, folderFields,
                           "gam user <email> copy drivefile id:<FolderID> teamdriveparentid <SharedDriveID> recursive "
                           + "copysubfilesownedby others duplicatefolders merge duplicatefiles skip excludetrashed suppressnotselectedmessages",
                           "Step 2 of 2, after the move. Copies the files still in the folder that someone else owns into the same folders "
                           + "in the drive. The originals stay with their owners. A file already there by name is skipped, so running it "
                           + "again copies nothing twice.") { v in
                .write(try GamCommands.copyRestOfFolderToSharedDrive(email: v("email"), folderID: PythonText.strip(v("folder_id")),
                                                                     driveID: PythonText.strip(v("drive_id"))))
            },
            CuratedCommand("build.print_forwarding", "Users", forwarding, "List forwarding addresses", .read, [person()],
                           "gam user <email> print forwardingaddresses", "Show the addresses this user may forward mail to.") { v in
                .read(GamCommands.printForwardingAddresses(email: v("email")))
            },
            CuratedCommand("build.create_alias", "Aliases", "", "Add an alias to a user", .change,
                           [field("alias", "New alias address", .email), person()],
                           "gam create alias <alias> user <email>",
                           "Give the user an additional email address that delivers to their mailbox.") { v in
                .write(GamCommands.createUserAlias(alias: v("alias"), email: v("email")))
            },
            CuratedCommand("build.delete_alias", "Aliases", "", "Remove an alias", .destructive,
                           [field("alias", "Alias address", .email)],
                           "gam delete alias <alias>", "Remove an email alias so it no longer delivers anywhere.") { v in
                .write(GamCommands.deleteAlias(alias: v("alias")))
            },
            CuratedCommand("build.add_group_member", "Groups", "", "Add member to group", .change,
                           [field("group", "Group", .group), field("member", "Member", .user),
                            field("role", "Role", .choice, choices: GamCommands.GroupRole.allCases.map(\.rawValue),
                                  default: GamCommands.GroupRole.member.rawValue)],
                           "gam update group <group> add <role> <member>",
                           "Add someone to a group as a member, manager, or owner.") { v in
                .write(GamCommands.addGroupMember(group: v("group"), member: v("member"),
                                                  role: try GamCommands.GroupRole(validating: v("role"))))
            },
            CuratedCommand("build.remove_group_member", "Groups", "", "Remove member from group", .change,
                           [field("group", "Group", .group), field("member", "Member", .user)],
                           "gam update group <group> remove <member>", "Remove someone from a group.") { v in
                .write(GamCommands.removeGroupMember(group: v("group"), member: v("member")))
            },
            CuratedCommand("build.create_group", "Groups", "", "Create a group", .change,
                           [field("email", "Group email", .email), field("name", "Display name", .text, required: false),
                            field("description", "Description", .text, required: false)],
                           "gam create group <email> name <name> description <desc>",
                           "Create a new Google Group; optionally set its display name and description.") { v in
                .write(GamCommands.createGroup(email: v("email"), name: v("name"), description: v("description")))
            },
            // Destructive (roadmap 5.1): members, settings, aliases and the archive go with it.
            CuratedCommand("build.delete_group", "Groups", "", "Delete a group", .destructive, [field("group", "Group", .group)],
                           "gam delete group <group> noactionifalias",
                           "Delete a group, with its members list, settings, aliases and conversations. Named by its own address: GAM "
                           + "refuses one of its aliases rather than delete the group behind it.") { v in
                .write(try GamCommands.deleteGroup(group: v("group")))
            },
            // Org units (roadmap 4.2, GamGUI #169): moving people is on Users; these shape the tree.
            CuratedCommand("build.create_org_unit", "Organizational Units", "", "Create an org unit", .change,
                           [field("path", "Path", .text, placeholder: "/Sales/East"),
                            field("description", "Description", .text, required: false)],
                           "gam create org <path> description <desc>",
                           "Create an org unit at a full path. Its parent must already exist; settings it inherits come from that parent.") { v in
                .write(GamCommands.createOrgUnit(path: try orgUnit(v("path")), description: v("description")))
            },
            CuratedCommand("build.rename_org_unit", "Organizational Units", "", "Rename an org unit", .change,
                           [field("org_unit", "Org unit", .text, placeholder: "/Sales/East"), field("name", "New name", .text)],
                           "gam update org <org unit> name <name>",
                           "Rename an org unit. Its path changes, and so do the paths of the units inside it.") { v in
                .write(GamCommands.renameOrgUnit(orgUnit: try orgUnit(v("org_unit")), name: v("name")))
            },
            // Destructive: the unit's own settings go with it. Google refuses one that still holds people, devices or units.
            CuratedCommand("build.delete_org_unit", "Organizational Units", "", "Delete an org unit", .destructive,
                           [field("org_unit", "Org unit", .text, placeholder: "/Sales/East")],
                           "gam delete org <org unit>",
                           "Delete an empty org unit, and the settings made on it. Google refuses one that still holds people, devices "
                           + "or other units: move them out first.") { v in
                .write(GamCommands.deleteOrgUnit(orgUnit: try orgUnit(v("org_unit"))))
            },
            CuratedCommand("build.set_organization", "Users", "Profile", "Set title / department", .change,
                           [person(), field("title", "Title", .text, required: false),
                            field("department", "Department", .text, required: false)],
                           "gam update user <email> organization title <t> department <d> primary",
                           "Set the user's job title and department on their directory profile.") { v in
                .write(GamCommands.updateOrganization(email: v("email"), title: v("title"), department: v("department")))
            },
            CuratedCommand("build.reset_password", "Users", "", "Reset password (random)", .destructive, [person()],
                           "gam update user <email> password random changepassword off",
                           "Set the user's password to a new random value, locking out the old one.") { v in
                .write(GamCommands.resetPassword(email: v("email")))
            },
            CuratedCommand("build.signout_user", "Users", "", "Sign out everywhere", .change, [person()],
                           "gam user <email> signout",
                           "End all of the user's active sessions everywhere (forces re-login; does not change the password).") { v in
                .write(GamCommands.signOutUser(email: v("email")))
            },
            CuratedCommand("build.undelete_user", "Users", "", "Undelete account", .change,
                           [field("email", "Deleted user email", .email, takesUniqueID: true)],
                           "gam undelete user <email>",
                           "Restore a recently deleted account (within Google's ~20-day recovery window).") { v in
                .write(GamCommands.undeleteUser(email: v("email")))
            },
            // Handed-over ownership can't be taken back by a second transfer (docs/domains/offboarding.md). Drive names its privacy
            // level so every file moves, private and shared, as offboarding does; GAM refuses a level for calendar alone.
            // Destructive (roadmap 5.1): the address they sign in with changes, and anything that knows them by it breaks.
            CuratedCommand("build.rename_user", "Users", "", "Rename a user (change their address)", .destructive,
                           [person("email", "User (their address now)"), field("new_email", "New address", .email)],
                           "gam update user <email> primaryemail <new address> noactionifalias",
                           "Change a user's primary address. They sign in with the new one, and Google keeps the old one as an alias so "
                           + "mail to it still arrives. Google refuses an address someone already has. Named by their address now: GAM "
                           + "refuses an alias rather than rename the account behind it.") { v in
                .write(try GamCommands.renameUser(email: v("email"), newEmail: v("new_email")))
            },
            // Destructive (roadmap 5.1): an admin role takes effect at once, up to the whole domain's (_SEED_ADMIN_ROLE).
            CuratedCommand("build.create_admin", "Administrators", "", "Add an admin role", .destructive,
                           [person("email", "User or group"), field("role", "Role", .text, placeholder: "_HELP_DESK_ADMIN_ROLE"),
                            field("org_unit", "Org unit", .text, required: false, placeholder: "/Sales (blank: the whole organization)")],
                           "gam create admin <email> <role> customer|org_unit <org unit>",
                           "Give a user or group an admin role, over the whole organization or one org unit, in effect at once. The role "
                           + "is its name as Google keeps it: built-in roles read like _HELP_DESK_ADMIN_ROLE, and _SEED_ADMIN_ROLE is Super "
                           + "Admin. An alias counts as the account or group it belongs to. `print adminroles` lists every name. GAM prints the assignment's ID. Taking a role back isn't offered "
                           + "here: use the Admin console, or Close Out for a leaver.") { v in
                .write(try GamCommands.createAdmin(email: v("email"), role: v("role"), orgUnit: v("org_unit")))
            },
            CuratedCommand("build.transfer_data", "Data Transfers", "", "Transfer Drive/Calendar ownership", .destructive,
                           [person("old_owner", "From user"),
                            field("service", "Service", .choice, choices: transferServices, default: "drive"),
                            field("new_owner", "To user", .user)],
                           "gam create datatransfer <old> <service> <new> [all]",
                           "Hand a departing user's Drive (private and shared files) or Calendar content to another user.") { v in
                let service = v("service")
                let drive = service.split(separator: ",", omittingEmptySubsequences: false).contains("drive")
                return .write(GamCommands.createDataTransfer(oldOwner: v("old_owner"), service: service, newOwner: v("new_owner"),
                                                             privacy: drive ? .all : nil))
            },
            CuratedCommand("build.suspend_user", "Users", "", "Suspend account", .destructive, [person()],
                           "gam update user <email> suspended on",
                           "Block the user from signing in, without deleting the account (reversible).") { v in
                .write(GamCommands.setSuspended(email: v("email"), suspended: true))
            },
        ]
    }()

    /// GamGUI's `TRANSFER_SERVICES`: `drive,calendar` is one `<DataTransferServiceList>` element, both in one transfer (two
    /// overlapping transfers for one person get Google's 409).
    static let transferServices = ["drive", "calendar", "drive,calendar"]

    private init(_ id: String, _ category: String, _ subcategory: String, _ name: String, _ risk: CommandCatalog.Risk,
                 _ fields: [Field], _ syntax: String, _ description: String,
                 build: @escaping @Sendable (_ value: (String) -> String) throws -> Built) {
        self.id = id
        self.category = category
        self.subcategory = subcategory
        self.name = name
        self.risk = risk
        self.fields = fields
        self.syntax = syntax
        self.description = description
        self.build = build
    }

    private static func person(_ key: String = "email", _ label: String = "User") -> Field {
        field(key, label, .targetUser)
    }

    /// GamGUI's `_org_unit`: a Builder org-unit slot, refused when it names the root. GAM reads `root` (and `/`) as the top-level
    /// unit, so a unit someone means to call "root" would rename or delete the whole organization's.
    static func orgUnit(_ value: String) throws -> String {
        let stripped = PythonText.strip(value)
        if stripped.isEmpty || stripped == "/" || PythonText.lower(stripped) == "root" {
            throw GamCommands.Invalid.argument("That is the top-level org unit. Name the unit by its full path, such as /Sales/East")
        }
        return value
    }

    private static func field(_ key: String, _ label: String, _ kind: Field.Kind, required: Bool = true, choices: [String] = [],
                              default defaultValue: String = "", placeholder: String = "", hints: [String] = [],
                              hintNote: String = "", takesUniqueID: Bool = false) -> Field {
        Field(key: key, label: label, kind: kind, required: required, choices: choices, defaultValue: defaultValue,
              placeholder: placeholder, hints: hints, hintNote: hintNote, takesUniqueID: takesUniqueID)
    }
}
