import ChangeCore
import Foundation
import GamEngine
import Observation
import Setup
import Vault

/// One person's groups, mail delegates, auto-reply and signature, read live when their page opens (GamGUI's `/users/groups` and
/// `/users/delegates`, lazy-loaded the same way). Kept only for the tenant, generation and person they were
/// read for, so a switch never shows one tenant's memberships as another's; the last few people are kept,
/// so pages open in two windows each keep their own.
@MainActor
@Observable
public final class UserAccess {
    public struct Lists: Sendable, Equatable {
        /// Group addresses the person is a member of.
        public let groups: [String]
        /// Addresses delegated access to the person's mailbox (`print delegates`), read on its own: Gmail off
        /// for the person fails this read (GAM exits 73), never their groups.
        public let delegates: Result<[String], Problem>
        /// Their auto-reply (`show vacation`), read on its own: a person without Gmail still shows their
        /// groups and delegates (GamGUI loads each panel separately).
        public let vacation: Result<Vacation, Problem>
        /// Their Gmail signature (`show signature`) as GAM showed it, read by GamGUI's reader
        /// (`Signature.parseShown`), "" when none is set. On its own too: Gmail off fails only this.
        public let signature: Result<String, Problem>
    }

    private struct Loaded {
        let email: String
        let domain: Domain
        let generation: Int
        /// When the read started: a slower, older read of the same person never replaces it.
        let serial: Int
        let result: Result<Lists, Problem>
    }

    /// A person as read for one tenant.
    private struct Key: Hashable {
        let email: String
        let domain: Domain
        let generation: Int
    }

    public struct Problem: Error, Sendable, Equatable {
        public let summary: String
    }

    private let setup: SetupModel
    private let runner: AuthenticatedRunner?
    /// The people read, newest first, kept per person: two windows' pages never evict each other's lists.
    /// Bounded (invariant 9), and only the connected tenant's are kept.
    private var loaded: [Loaded] = []
    /// The people being read, for the tenant they're read for: an old tenant's read never shows as this one's.
    private var reading = ReadsInFlight<Key>()
    private let keep: Int
    /// Tests only: the mock's state folder, so a read sees what a write just changed.
    var environment: [String: String] = [:]

    public init(setup: SetupModel, runner: AuthenticatedRunner?, keep: Int = 8) {
        self.setup = setup
        self.runner = runner
        self.keep = keep
    }

    /// A read of `email` is waiting or running.
    public func isReading(_ email: String) -> Bool {
        guard let domain = setup.active else { return false }
        return reading.isRunning(Key(email: email, domain: domain, generation: setup.generation))
    }

    /// The lists for `email`, while they belong to the connected tenant.
    public func lists(for email: String) -> Lists? {
        guard let loaded = current(email), case .success(let lists) = loaded.result else { return nil }
        return lists
    }

    public func problem(for email: String) -> String? {
        guard let loaded = current(email), case .failure(let problem) = loaded.result else { return nil }
        return problem.summary
    }

    private func current(_ email: String) -> Loaded? {
        loaded.first { $0.email == email && $0.domain == setup.active && $0.generation == setup.generation }
    }

    /// Four reads as the connected domain: `print groups member`, `print delegates`, `show vacation`,
    /// `show signature`.
    /// `delay` holds them back, reading from the start: a page that opens and is left within it reads
    /// nothing (arrowing down the list).
    public func load(_ email: String, after delay: Duration = .zero) async {
        guard let domain = setup.active, let runner else { return }
        let generation = setup.generation
        let key = Key(email: email, domain: domain, generation: generation)
        let serial = reading.start(key)
        defer { reading.end(key, serial) }
        if delay > .zero {
            guard (try? await Task.sleep(for: delay)) != nil else { return }
        }
        // The four reads at once: each is its own gam call.
        let environment = environment
        async let groupsRead = Self.result { try await Self.read(GamCommands.printGroups(member: email), with: runner, as: domain, environment) }
        async let delegatesRead = Self.result { try await Self.read(GamCommands.printDelegates(email: email), with: runner, as: domain, environment) }
        async let vacationRead = Self.result { try await Self.read(GamCommands.showVacation(email: email), with: runner, as: domain, environment) }
        async let signatureRead = Self.result { try await Self.read(GamCommands.showSignature(email: email), with: runner, as: domain, environment) }
        let (groups, delegates, vacation, signature) = await (groupsRead, delegatesRead, vacationRead, signatureRead)
        guard !Task.isCancelled else { return }
        let result: Result<Lists, Problem> = groups.map { groups in
            Lists(groups: Self.groups(from: groups), delegates: delegates.map(Self.delegates(from:)),
                  vacation: vacation.map(Vacation.init(showText:)), signature: signature.map(Signature.parseShown))
        }
        // A switch while reading: these belong to the old tenant, so they're dropped.
        guard !Task.isCancelled, setup.active == domain, setup.generation == generation,
              current(email).map({ $0.serial < serial }) ?? true
        else { return }
        loaded.removeAll { $0.email == email || $0.domain != domain || $0.generation != generation }
        loaded.insert(Loaded(email: email, domain: domain, generation: generation, serial: serial, result: result), at: 0)
        if loaded.count > keep { loaded.removeLast(loaded.count - keep) }
    }

    /// The person's mail delegates, read now as the connected domain and not kept: offboarding's preview
    /// decides on them (GamGUI's `list_delegates`, read live by `_delegate_warning`). A failure is GAM's own
    /// words (`GamError.message`), which that warning quotes.
    public func delegates(of email: String) async -> Result<[String], Problem> {
        await readNow(GamCommands.printDelegates(email: email), parse: Self.delegates(from:))
    }

    /// The secondary calendars the person owns, hidden ones included, read now and not kept: offboarding's preview
    /// warns that the transfer doesn't move them and the delete loses them. A failure is GAM's own words.
    /// GAM skips a refused token without a word (validateCalendar, then `if not cal: continue`): the titles alone, exit 0, which reads
    /// as none, and the delete loses what it didn't see. Its "Getting Calendars for" comes only once the service is built
    /// (`show_gettings`, on by default and never turned off here): none without it isn't an answer.
    public func ownedSecondaryCalendars(of email: String) async -> Result<[UserCalendar], Problem> {
        guard let domain = setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let read = GamCommands.printOwnedSecondaryCalendars(email: email)
        do {
            let result = try await runner.run(read, as: domain, extraEnvironment: environment)
            return Self.outcome(result, argv: read.argv) { GamOutput.records($0).map(UserCalendar.init(record:)) }.flatMap { calendars in
                calendars.isEmpty && !result.stderr.contains("Getting Calendars for")
                    ? .failure(Problem(summary: "GAM returned nothing for this person's calendars, so they may not have been read.")) : .success(calendars)
            }
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    /// The tenant reads are on now, for a change to hold its preview to.
    public var tenant: (domain: Domain, generation: Int)? { setup.active.map { ($0, setup.generation) } }

    /// The person's Gmail filters, read now and not kept: offboarding's "Remove filters that forward" deletes those
    /// that forward, and its run reads them again on the plan's `domain` first. A failure is GAM's own words (Gmail off
    /// for the person, say).
    public func mailFilters(of email: String, in domain: Domain? = nil) async -> Result<[Offboarding.MailFilter], Problem> {
        await readNow(GamCommands.printFilters(email: email), in: domain) { GamOutput.records($0).map(Offboarding.MailFilter.init(record:)) }
    }

    /// The Vault holds that cover the person, read now and not kept: offboarding's preview warns that a hold stops
    /// the transfer and the delete. A failure is GAM's own words (an admin without Vault access, say).
    public func vaultHolds(of email: String) async -> Result<[Offboarding.VaultHold], Problem> {
        await readNow(GamCommands.printVaultHolds(email: email)) { GamOutput.records($0).map(Offboarding.VaultHold.init(record:)) }
    }

    /// The data transfers from the person, read now and not kept: deleting them before one finishes loses what hasn't moved.
    /// GAM writes the `id` title even with no transfer: output without it never answered, and is unread, never "none"
    /// (GamGUI #183, invariant 10).
    public func dataTransfers(of email: String) async -> Result<[Offboarding.DataTransfer], Problem> {
        switch await readNow(GamCommands.printDataTransfers(oldOwner: email), parse: { GamOutput.titled($0, column: "id") }) {
        case .success(let records?): .success(records.map(Offboarding.DataTransfer.init(record:)))
        case .success(nil): .failure(Problem(summary: "GAM answered without the data transfers."))
        case .failure(let problem): .failure(problem)
        }
    }

    // MARK: Close Out (roadmap 4.5, GamGUI #183): each read strict, its titles required

    /// The groups `email` is a direct member of. GAM writes the `email` title even for none; output without it never
    /// answered, and is unread, never "in no group".
    public func closeOutGroups(of email: String, in pinned: Domain? = nil) async -> Result<[String], Problem> {
        switch await readNow(GamCommands.printGroups(member: email), in: pinned, parse: { GamOutput.titled($0, column: "email") }) {
        case .success(let records?):
            .success(records.map { PythonText.strip($0["email"]?.string ?? "") }.filter { $0.contains("@") })
        case .success(nil): .failure(Problem(summary: "GAM answered without \(email)'s groups, so which they're in can't be told."))
        case .failure(let problem): .failure(problem)
        }
    }

    /// The admin roles assigned to `email` directly. Without the titles the read never answered, and a row without its
    /// assignment ID could never be removed by name, so it fails the read too.
    public func closeOutRoles(of email: String, in pinned: Domain? = nil) async -> Result<[Compromised.AdminRole], Problem> {
        switch await readNow(GamCommands.printAdmins(user: email), in: pinned, parse: { GamOutput.titled($0, column: "roleAssignmentId") }) {
        case .success(let records?):
            let roles = records.map(Compromised.AdminRole.init(record:))
            guard roles.allSatisfy({ !$0.id.isEmpty && $0.id.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } }) else {
                return .failure(Problem(summary: "GAM listed an admin role of \(email)'s without its assignment ID, so it can't be named."))
            }
            return .success(roles)
        case .success(nil): return .failure(Problem(summary: "GAM answered without \(email)'s admin roles, so which they hold can't be told."))
        case .failure(let problem): return .failure(problem)
        }
    }

    // MARK: Check Account (the compromised-account response): each read now, not kept, GAM's own words when it fails

    /// The account with its 2-Step Verification and recovery details (`Compromised.accountFields`): an alias reads as the
    /// account that owns it, as `account(_:in:)` does.
    public func compromisedAccount(_ email: String) async -> Result<GamUser, Problem> {
        await readNow(GamCommands.infoUser(email: email, fields: Compromised.accountFields)) { GamUser(record: GamOutput.one($0)) }
    }

    /// Every Gmail filter, with what it matches and does: offboarding's read, read for all of them.
    public func filters(of email: String) async -> Result<[Compromised.Filter], Problem> {
        await readNow(GamCommands.printFilters(email: email)) { GamOutput.records($0).map(Compromised.Filter.init(record:)) }
    }

    /// Auto-forwarding as Gmail has it; nil when GAM printed no row for the person.
    public func forwarding(of email: String) async -> Result<Compromised.Forwarding?, Problem> {
        await readNow(GamCommands.printForward(email: email)) { Compromised.Forwarding(records: GamOutput.records($0)) }
    }

    public func forwardingAddresses(of email: String) async -> Result<[Compromised.ForwardingAddress], Problem> {
        await readNow(GamCommands.printForwardingAddresses(email: email)) {
            GamOutput.records($0).map(Compromised.ForwardingAddress.init(record:))
        }
    }

    /// The apps given access to `email`'s account.
    public func connectedApps(of email: String, in pinned: Domain? = nil) async -> Result<[ConnectedApps.App], Problem> {
        guard let read = try? GamCommands.printTokens(user: email) else {
            return .failure(Problem(summary: "Couldn't read the connected apps: “\(email)” isn't one email address."))
        }
        return await readNow(read, in: pinned) { ConnectedApps.apps(ConnectedApps.grants($0)) }
    }

    /// Every active person's connected apps and AI agents (GamGUI's `connected_apps`, #200), from a fresh directory read: one
    /// Directory API call a person, `gamParallel` at once. One process visiting each in turn took ~2.6 hours at 20,000 people and
    /// was cut off at its hour. Someone whose worker didn't end cleanly is counted unread; the parent's own failure, or nobody
    /// read with their workers failing (a refused admin token), is a problem, never "no apps".
    public func everyonesConnectedApps(in pinned: Domain? = nil) async -> Result<ConnectedApps.Everyone, Problem> {
        let people: [String]
        switch await activePeople(in: pinned) {
        case .success(let found): people = found
        case .failure(let problem): return .failure(problem)
        }
        switch await parallelRead(GamCommands.parallelPrintTokens(people: people), people: people, "apps", in: pinned) {
        case .failure(let problem): return .failure(problem)
        case .success(let (stdout, unread)):
            // Off the main actor: on a large tenant this is hundreds of thousands of rows.
            let apps = await Task.detached { ConnectedApps.apps(ConnectedApps.grants(stdout)) }.value
            return .success(ConnectedApps.Everyone(apps: apps, unread: unread))
        }
    }

    /// GamGUI's `_parallel_read` (#200): a parallel read's merged CSV, and how many of `people` didn't end with 0
    /// (`MailReview.ends`). The parent exits 0 whatever its workers did, so any other exit is its own failure. Nobody ended 0
    /// and some failed: GAM's own error, the most common code with what the workers said. People ended 0 but no table (GAM
    /// writes the merged titles once anyone ran): a problem, never "none".
    private func parallelRead(_ read: GamRead, people: [String], _ what: String, in pinned: Domain?)
        async -> Result<(stdout: String, unread: Int), Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let result: GamResult
        do {
            result = try await runner.run(read, as: domain, timeout: MailReview.parallelTimeout(people: people.count),
                                          extraEnvironment: environment)
        } catch is CancellationError {
            return .failure(Self.interrupted)
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
        guard result.exitCode == 0 else {
            return .failure(Problem(summary: GamError(exitCode: result.exitCode, stderr: result.stderr, argv: read.argv).message))
        }
        guard !result.stdoutTruncated, !result.stderrTruncated else {
            return .failure(Problem(summary: "GAM printed more than this app reads at once, so not every person's \(what) was read."))
        }
        let ends = MailReview.ends(result.stderr)
        let everyone = Set(people.map { PythonText.lower(PythonText.strip($0)) }.filter { !$0.isEmpty })
        let failed = everyone.compactMap { ends[$0] }.filter { $0 != 0 }
        let anyRead = everyone.contains { ends[$0] == 0 }
        if !anyRead, !failed.isEmpty {
            let counts = Dictionary(grouping: failed, by: { $0 }).mapValues(\.count)
            let code = counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }!.key
            return .failure(Problem(summary: GamError(exitCode: Int32(code), stderr: MailReview.said(result.stderr), argv: read.argv).message))
        }
        if anyRead, PythonText.strip(result.stdout).isEmpty {
            return .failure(Problem(summary: "GAM read people's \(what) but wrote no table, so it can't be told."))
        }
        return .success((result.stdout, everyone.filter { ends[$0] != 0 }.count))
    }

    /// Reports' mail review (roadmap 3.2, GamGUI's `mail_review`, #198): the forwarding that is on, and every mail delegate, of
    /// each active person, from a fresh directory read. Two reads, one Gmail call a person each, `gamParallel` at once: one GAM
    /// process visiting each person in turn took ~5 hours for both at 20,000 people and was cut off at its hour.
    /// `MailReview.accountForParallel` accounts for every person from each worker's own lines; the parent's own failure, a
    /// directory read that failed, or stderr cut off at the runner's cap is a problem, and someone it never finished is
    /// skipped, never "none" (invariant 10).
    public func mailReview(in pinned: Domain? = nil) async -> Result<MailReview, Problem> {
        let people: [String]
        switch await activePeople(in: pinned) {
        case .success(let found): people = found
        case .failure(let problem): return .failure(problem)
        }
        let forward = await mailRead(GamCommands.parallelPrintForward(people: people), people: people, "forwarding", in: pinned)
        guard case .success(let (forwarding, forwardingAccounts)) = forward else {
            if case .failure(let problem) = forward { return .failure(problem) }
            return .failure(Self.interrupted)
        }
        let delegates = await mailRead(GamCommands.parallelPrintDelegates(people: people), people: people, "delegates", in: pinned)
        guard case .success(let (delegations, delegationAccounts)) = delegates else {
            if case .failure(let problem) = delegates { return .failure(problem) }
            return .failure(Self.interrupted)
        }
        return .success(MailReview(forwarding: MailReview.forwarding(forwarding), forwardingAccounts: forwardingAccounts,
                                   delegations: MailReview.delegations(delegations), delegationAccounts: delegationAccounts))
    }

    /// The active people (not suspended), from a fresh directory read: the list each parallel read is given. A read without
    /// the `primaryEmail` title never answered, so it is a problem, never nobody.
    private func activePeople(in pinned: Domain?) async -> Result<[String], Problem> {
        let read = GamCommands.printUsers(fields: GamCommands.cacheFields)
        let found = await readNow(read, in: pinned, timeout: GamRunner.domainWideTimeout) { stdout in
            GamOutput.titled(stdout, column: "primaryEmail").map { $0.map(GamUser.init(record:)) }
        }
        switch found {
        case .success(let users?): return .success(users.filter { !$0.suspended }.map(\.primaryEmail))
        case .success(nil): return .failure(Problem(summary: "GAM answered without the directory, so whose mail to review can't be told."))
        case .failure(let problem): return .failure(problem)
        }
    }

    private func mailRead(_ read: GamRead, people: [String], _ what: String, in pinned: Domain?)
        async -> Result<([GamOutput.Record], MailReview.Accounted), Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let result: GamResult
        do {
            result = try await runner.run(read, as: domain, timeout: MailReview.parallelTimeout(people: people.count),
                                          extraEnvironment: environment)
        } catch is CancellationError {
            return .failure(Self.interrupted)
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
        // The parent's own exit: a usage error, its sign-in. A worker's failure never sets it; its End line says it.
        guard result.exitCode == 0 else {
            return .failure(Problem(summary: GamError(exitCode: result.exitCode, stderr: result.stderr, argv: read.argv).message))
        }
        guard !result.stdoutTruncated, !result.stderrTruncated else {
            return .failure(Problem(summary: "GAM printed more than this app reads at once, so not every account's \(what) was read."))
        }
        let accounted = MailReview.accountForParallel(result.stderr, people: people)
        let table = !PythonText.strip(result.stdout).isEmpty
        // The merged CSV is written once at the end, titles and all, when anyone was read: no table then isn't "none".
        if accounted.read > 0, !table {
            return .failure(Problem(summary: "GAM read accounts' \(what) but wrote no table, so it can't be told."))
        }
        return .success((table ? GamOutput.records(result.stdout) : [], accounted))
    }

    /// Every shared drive, as the admin (roadmap 4.7, GamGUI's `shared_drives`). Exit 60 with the titles is GAM's own "none";
    /// exit 0 with no row isn't (GAM writes the titles alone when Google refuses its token without a word), and neither is
    /// output without the `id` titles: both are unread.
    public func sharedDrives(in pinned: Domain? = nil) async -> Result<[SharedDrives.Drive], Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let read = GamCommands.printSharedDrives()
        let result: GamResult
        do { result = try await runner.run(read, as: domain, extraEnvironment: environment) } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
        guard result.exitCode == 0 || result.exitCode == 60 else {
            return .failure(Problem(summary: GamError(exitCode: result.exitCode, stderr: result.stderr, argv: read.argv).message))
        }
        let lines = result.stdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !result.stdoutTruncated, let start = lines.firstIndex(where: { line in
            line.split(separator: ",", omittingEmptySubsequences: false).contains { PythonText.strip(String($0)) == "id" }
        }) else {
            return .failure(Problem(summary: "GAM ended without listing the shared drives, so they can't be told."))
        }
        let drives = GamOutput.records(lines[start...].joined(separator: "\n")).compactMap(SharedDrives.Drive.init(record:))
        if drives.isEmpty, result.exitCode != 60 {
            return .failure(Problem(summary: "GAM listed no shared drive without saying there are none, so they can't be told."))
        }
        return .success(drives.sorted { a, b in
            let x = PythonText.lower(a.name), y = PythonText.lower(b.name)
            return x != y ? x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars) : a.id < b.id
        })
    }

    /// What `folderID` holds, by who owns each file, read now as its owner (roadmap 4.8: the move's preview, GamGUI's
    /// `folder_count`). The read lists the folder itself, so a folder that was read is never "no row": exit 60 (printFileList's
    /// no row, which it also gives a folder it couldn't find) is unknown with what GAM said, and so is output without the
    /// folder's own row or the `id` titles. Any other failure is GAM's words.
    public func folderCount(_ email: String, folderID: String, domains: [String], in pinned: Domain? = nil)
        async -> Result<SharedDrives.FolderCount, Problem> {
        guard let read = try? GamCommands.printFolderFiles(email: email, folderID: folderID) else {
            return .failure(Problem(summary: "“\(folderID)” isn't a folder ID, or “\(email)” isn't one address."))
        }
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let result: GamResult
        do { result = try await runner.run(read, as: domain, extraEnvironment: environment) } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
        if result.exitCode == 60 {
            let said = PythonText.lines(PythonText.strip(result.stderr)).last.map { " GAM said: \(PythonText.strip($0))" } ?? ""
            return .failure(Problem(summary: "GAM didn't list folder \(folderID): it may not exist, or \(email) can't see it.\(said)"))
        }
        guard result.exitCode == 0 else {
            return .failure(Problem(summary: GamError(exitCode: result.exitCode, stderr: result.stderr, argv: read.argv).message))
        }
        guard !result.stdoutTruncated, let records = GamOutput.titled(result.stdout, column: "id") else {
            return .failure(Problem(summary: "GAM ended without listing the folder, so what would move can't be told."))
        }
        return SharedDrives.countFolder(records, email: email, domains: domains, folderID: folderID)
            .mapError { Problem(summary: $0.why) }
    }

    /// One shared drive's members, read now: a run that didn't print that drive's one row is unread (`SharedDrives.members`).
    public func driveMembers(_ driveID: String, in pinned: Domain? = nil) async -> Result<[SharedDrives.Member], Problem> {
        guard let read = try? GamCommands.printDriveMembers(driveID: driveID) else {
            return .failure(Problem(summary: "“\(driveID)” isn't a shared drive ID."))
        }
        switch await readNow(read, in: pinned, parse: { GamOutput.records($0) }) {
        case .failure(let problem): return .failure(problem)
        case .success(let records):
            do throws(SharedDrives.Unread) { return .success(try SharedDrives.members(records, driveID: driveID)) } catch {
                return .failure(Problem(summary: error.reason))
            }
        }
    }

    /// A group's seven settings (roadmap 4.4), read now. A run without one record never answered; a record missing any setting
    /// (an abuse@ or postmaster@ group's, which GAM skips) is unread: neither is "the defaults".
    public func groupSettings(_ group: String, in pinned: Domain? = nil) async -> Result<[GroupSettings.Setting], Problem> {
        guard let read = try? GamCommands.infoGroupSettings(group: group) else {
            return .failure(Problem(summary: "“\(group)” isn't one group address."))
        }
        switch await readNow(read, in: pinned, parse: { GamOutput.records($0) }) {
        case .failure(let problem): return .failure(problem)
        case .success(let records):
            guard records.count == 1, let settings = GroupSettings.read(records[0]) else {
                return .failure(Problem(summary: "GAM answered without the group's settings, so they can't be told."))
            }
            return .success(settings)
        }
    }

    /// The domains an internal address ends in (GamGUI's `tenant_domains`): the primary, then every secondary and domain alias
    /// from one `print domains formatjson` (`AuditRuns.domainsFrom`), kept for the tenant read. A failed read (the grant may lack
    /// the domain scope) is the primary alone, read again after `domainsRetry`, not on every toggle. External Only's lens.
    public func tenantDomains() async -> [String] {
        guard let tenant else { return [] }
        let primary = tenant.domain.name
        if let held = domainsHeld, held.domain == tenant.domain, held.generation == tenant.generation,
           held.ok || Date().timeIntervalSince(held.at) < Self.domainsRetry {
            return held.domains
        }
        let found = await readNow(GamCommands.printDomains(), in: tenant.domain) { AuditRuns.domainsFrom(GamOutput.records($0)) }
        var domains = [primary]
        for name in (try? found.get()) ?? [] where !name.isEmpty && !domains.contains(name) { domains.append(name) }
        let ok = (try? found.get()) != nil
        guard self.tenant.map({ $0.domain == tenant.domain && $0.generation == tenant.generation }) == true else { return domains }
        domainsHeld = (tenant.domain, tenant.generation, domains, ok, Date())
        return domains
    }

    @ObservationIgnored private var domainsHeld: (domain: Domain, generation: Int, domains: [String], ok: Bool, at: Date)?
    /// GamGUI's `DOMAINS_RETRY`.
    public nonisolated static let domainsRetry: TimeInterval = 600

    /// Every license seat (roadmap 4.3), read now: `print licenses`, no product named. It passes over a product Google won't let
    /// it read without a word, so only what it lists is acted on (`Licenses`).
    public func licenses(in pinned: Domain? = nil) async -> Result<[Licenses.Seat], Problem> {
        await readNow(GamCommands.printLicenses(), in: pinned, timeout: ActivityLogs.timeout) {
            GamOutput.records($0).map(Licenses.Seat.init(record:))
        }
    }

    /// The org unit tree (roadmap 4.2): every path, the root first. Output without GAM's titles never answered: a problem,
    /// never "only /".
    public func orgUnits(in pinned: Domain? = nil) async -> Result<[String], Problem> {
        switch await readNow(GamCommands.printOrgUnits(), in: pinned, parse: OrgUnits.paths) {
        case .success(let paths?): .success(paths)
        case .success(nil): .failure(Problem(summary: "GAM answered without the org units, so where people can go can't be told."))
        case .failure(let problem): .failure(problem)
        }
    }

    /// The phones and tablets syncing the account (`GamCommands.printMobileDevices`).
    public func mobileDevices(of email: String) async -> Result<[Compromised.MobileDevice], Problem> {
        guard let read = try? GamCommands.printMobileDevices(user: email) else {
            return .failure(Problem(summary: "Couldn't read the devices: “\(email)” isn't one email address."))
        }
        let owner = PythonText.lower(email)
        return await readNow(read) { stdout in
            GamOutput.records(stdout).map(Compromised.MobileDevice.init(record:))
                .filter { $0.owners.contains { PythonText.lower($0) == owner } }
        }
    }

    /// The computers signed in with the account (`GamCommands.printDevices`), only those that list the person exactly; a
    /// refusal for want of the devices scope says how to grant it, by its cause (`Compromised.Computer.note(for:)`).
    public func computers(of email: String) async -> Result<[Compromised.Computer], Problem> {
        guard let domain = setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        guard let read = try? GamCommands.printDevices(user: email) else {
            return .failure(Problem(summary: "Couldn't read the computers: “\(email)” isn't one email address."))
        }
        do {
            let result = try await runner.run(read, as: domain, extraEnvironment: environment)
            guard result.exitCode == 0 else { throw GamError(exitCode: result.exitCode, stderr: result.stderr, argv: read.argv) }
            // GAM builds the service first and exits 0 with no word if a refreshed token was refused; a real none still prints
            // its header. Never a false all-clear on an attacker's computer.
            guard !PythonText.strip(result.stdout).isEmpty else {
                return .failure(Problem(summary: "GAM exited without an answer, so whether a computer is signed in can't be told. "
                    + "Its sign-in may have been refused: check the service account on Setup."))
            }
            return Self.outcome(result, argv: read.argv) { stdout in
                GamOutput.records(stdout).compactMap { Compromised.Computer(record: $0, owner: email) }
            }
        } catch let error as GamError {
            return .failure(Problem(summary: error.message + (Compromised.Computer.note(for: error).map { " " + $0 } ?? "")))
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    /// The Apps Script projects the person owns (`GamCommands.printScriptProjects`), the latest changed first. GAM's exit
    /// 60 is "none" only as `Compromised.ScriptProject.list` reads it; any other failure is said in GAM's words.
    public func scriptProjects(of email: String) async -> Result<[Compromised.ScriptProject], Problem> {
        guard let domain = setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        guard let read = try? GamCommands.printScriptProjects(user: email) else {
            return .failure(Problem(summary: "Couldn't read the Apps Script projects: “\(email)” isn't one email address."))
        }
        do {
            let result = try await runner.run(read, as: domain, extraEnvironment: environment)
            guard !result.stdoutTruncated else {
                return .failure(Problem(summary: "GAM printed more than \(GamRunner.outputCap / 1_048_576) MiB, so this wasn't all read."))
            }
            return .success(try Compromised.ScriptProject.list(result, argv: read.argv, user: email))
        } catch let error as GamError {
            return .failure(Problem(summary: error.message))
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    /// The auto-reply as it is now (`show vacation`), read on its own: Check Account's, never a page's cached lists. GAM's
    /// silence is unknown, never an auto-reply that's off (`MessageCopies.unanswered`).
    public func autoReply(of email: String) async -> Result<Vacation, Problem> {
        await readNow(GamCommands.showVacation(email: email)) { $0 }.flatMap { text in
            text.contains("Enabled:") ? .success(Vacation(showText: text)) : .failure(Problem(summary: MessageCopies.unanswered))
        }
    }

    /// Gmail always lists the primary, so an empty list is GAM's silence, never no send-as addresses.
    public func sendAs(of email: String) async -> Result<[Compromised.SendAs], Problem> {
        await readNow(GamCommands.printSendAs(email: email)) { GamOutput.records($0).map(Compromised.SendAs.init(record:)) }.flatMap { rows in
            rows.isEmpty ? .failure(Problem(summary: MessageCopies.unanswered)) : .success(rows)
        }
    }

    /// The person's drafts, the newest `Compromised.Draft.cap`: an attacker's session can leave thousands. None is no drafts.
    public func drafts(of email: String) async -> Result<[Compromised.Draft], Problem> {
        await listed(GamCommands.listMessages(email: email, query: "in:drafts", max: Compromised.Draft.cap))
    }

    private func listed(_ read: GamRead) async -> Result<[Compromised.Draft], Problem> {
        guard let domain = setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        do {
            return .success(try Compromised.Draft.list(try await runner.run(read, as: domain, timeout: Compromised.Draft.timeout,
                                                                          extraEnvironment: environment), argv: read.argv))
        } catch let error as GamError {
            return .failure(Problem(summary: error.message))
        } catch let incomplete as MessageCopies.Incomplete {
            return .failure(Problem(summary: incomplete.reason))
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    /// The admin roles assigned to the person directly (not through a group).
    public func adminRoles(of email: String) async -> Result<[Compromised.AdminRole], Problem> {
        await readNow(GamCommands.printAdmins(user: email)) { GamOutput.records($0).map(Compromised.AdminRole.init(record:)) }
    }

    /// GamGUI's "Search a mailbox": `email`'s messages matching the Gmail search `query`, the newest
    /// `GamCommands.messageCap`, Spam and Trash included, each with its recipients (`MailboxSearch`). None found is no
    /// messages, not a failure; a read cut off at the runner's cap is.
    /// The Chrome profiles signed in with `email`'s account (`ChromeProfiles`), on `pinned` or the connected domain.
    public func chromeProfiles(of email: String, in pinned: Domain? = nil) async -> Result<[ChromeProfiles.Profile], Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let read: GamRead
        do {
            read = try GamCommands.printChromeProfiles(user: email)
        } catch {
            return .failure(Problem(summary: "Couldn't read Chrome profiles: “\(email)” isn't one email address."))
        }
        do {
            return .success(try ChromeProfiles.profiles(try await runner.run(read, as: domain, extraEnvironment: environment), argv: read.argv))
        } catch let error as GamError {
            return .failure(Problem(summary: error.message + (ChromeProfiles.needsScope(error) ? " " + ChromeProfiles.scopeNote : "")))
        } catch let incomplete as MessageCopies.Incomplete {
            return .failure(Problem(summary: incomplete.reason))
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    // MARK: Google Classroom (read only)

    /// Classes a teacher or student is in, or every class, in the given states (`GamCommands.printCourses`). A person
    /// Classroom doesn't know is GAM's not-found, said by name; an admin token without the Classroom scopes points at Setup.
    /// `ownerEmail` off spares GAM a Directory read per owner (the class index).
    public func courses(teacher: String = "", student: String = "", states: [GamCommands.CourseState] = [],
                        ownerEmail: Bool = true, in pinned: Domain? = nil) async -> Result<[Classroom.Course], Problem> {
        let read: GamRead
        do {
            read = try GamCommands.printCourses(teacher: teacher, student: student, states: states, ownerEmail: ownerEmail)
        } catch {
            return .failure(Problem(summary: "“\(teacher.isEmpty ? student : teacher)” isn't one email address."))
        }
        let whose = teacher.isEmpty ? student : teacher
        return await classroom(read, in: pinned, about: whose.isEmpty ? "" : "“\(whose)”").map(Classroom.courses)
    }

    /// The classes `email` owns, in every state: what deleting the account would lose (a declined or suspended class too).
    /// Classroom answering that it doesn't know them as a teacher (GAM's not-found, exit 56) means they own none; any other
    /// failure is said, never taken as none (GamGUI's `courses_owned_by`, C1.5).
    public func coursesOwned(by email: String, in pinned: Domain? = nil) async -> Result<[Classroom.Course], Problem> {
        guard let read = try? GamCommands.printCourses(teacher: email) else {
            return .failure(Problem(summary: "“\(email)” isn't one email address."))
        }
        return await classroom(read, in: pinned, about: "“\(email)”", notFoundIsNone: true)
            .map { Classroom.owned(Classroom.courses($0), by: email) }
    }

    /// One class by its ID. A class GAM answered without a record for is a read that fell short, never "no such class".
    public func course(_ courseID: String, in pinned: Domain? = nil) async -> Result<Classroom.Course, Problem> {
        guard let read = try? GamCommands.printCourses(courseIDs: [courseID]) else {
            return .failure(Problem(summary: "“\(courseID)” isn't a Classroom class ID: it's digits only."))
        }
        return await classroom(read, in: pinned, about: "class \(courseID)").flatMap { records in
            guard let course = Classroom.courses(records).first(where: { $0.id == courseID }) else {
                return .failure(Problem(summary: "GAM answered without this class's record, so it can't be shown. Try again."))
            }
            return .success(course)
        }
    }

    /// One class's teachers and students. A roster GAM printed in a shape this can't read says so (`unreadable`).
    public func roster(_ courseID: String, in pinned: Domain? = nil) async -> Result<Classroom.Roster, Problem> {
        guard let read = try? GamCommands.printCourseParticipants(courseID: courseID) else {
            return .failure(Problem(summary: "“\(courseID)” isn't a Classroom class ID: it's digits only."))
        }
        return await classroom(read, in: pinned, about: "class \(courseID)").map { Classroom.roster($0, courseID: courseID) }
    }

    /// Every class in Classroom with its aliases and its people, for the roster compare (plan 2026-11-11 C3; GamGUI's
    /// `classroom_state`): two domain-wide GAM runs, one after the other, active, not-yet-accepted and archived classes alike
    /// (an archived class GamGUI made still carries its alias), paired by course ID (`Classroom.state`). Read only.
    public func classroomState(in pinned: Domain? = nil) async -> Result<Classroom.State, Problem> {
        guard let courses = try? GamCommands.printCourses(states: Classroom.compareStates, aliases: true),
              let participants = try? GamCommands.printAllCourseParticipants(states: Classroom.compareStates) else {
            return .failure(Problem(summary: Classroom.notRun))
        }
        let classes: [GamOutput.Record]
        switch await classroom(courses, in: pinned, about: "", timeout: GamRunner.domainWideTimeout) {
        case .success(let records): classes = records
        case .failure(let problem): return .failure(problem)
        }
        switch await classroom(participants, in: pinned, about: "", timeout: GamRunner.domainWideTimeout) {
        case .success(let people):
            // Pairing a district's classes and rosters is real work: not on the main actor.
            return .success(await Task.detached { Classroom.state(courses: classes, participants: people) }.value)
        case .failure(let problem):
            return .failure(problem)
        }
    }

    /// Every address of every account to its account's primary (`GamUser.primaryOfEveryAddress`), read fresh with their
    /// aliases (`print users`, as the directory reads it, whose fields name `aliases`): what the roster compare plans by, so a
    /// SIS address that is an alias is planned as its account, never as no account (GamGUI #128). Nil when it couldn't be
    /// read; the compare then says addresses weren't checked (GamGUI's).
    public func directoryAddresses(in pinned: Domain? = nil) async -> [String: String]? {
        let read = GamCommands.printUsers(fields: GamCommands.cacheFields)
        let found = await readNow(read, in: pinned, timeout: GamRunner.domainWideTimeout) { $0 }
        guard case .success(let stdout) = found else { return nil }
        return await Task.detached { GamUser.primaryOfEveryAddress(GamOutput.records(stdout).map(GamUser.init(record:))) }.value
    }

    /// A Classroom read, its failure in words: a missing scope points at Setup, not-found names what Classroom doesn't know
    /// (`about`: a teacher's address in quotes, or "class <id>"; empty for the index). Only fixed sentences and GAM's own
    /// scrubbed message reach the screen, never a Swift error's text (GamGUI's rule: a refusal is fixed words).
    /// `notFoundIsNone` reads GAM's not-found as no records (the classes someone owns).
    private func classroom(_ read: GamRead, in pinned: Domain?, about: String, notFoundIsNone: Bool = false,
                           timeout: Duration = GamRunner.defaultTimeout) async -> Result<[GamOutput.Record], Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        do {
            return .success(try Classroom.records(try await runner.run(read, as: domain, timeout: timeout, extraEnvironment: environment),
                                                  argv: read.argv))
        } catch let error as GamError {
            if Classroom.needsScope(error) { return .failure(Problem(summary: Classroom.scopeNote)) }
            if error.kind == .notFound, notFoundIsNone { return .success([]) }
            if error.kind == .notFound, !about.isEmpty { return .failure(Problem(summary: "Classroom doesn't know \(about).")) }
            return .failure(Problem(summary: error.message))
        } catch let incomplete as MessageCopies.Incomplete {
            return .failure(Problem(summary: incomplete.reason))
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch is CancellationError {
            return .failure(Problem(summary: "The read was stopped before it finished."))
        } catch {
            return .failure(Problem(summary: Classroom.notRun))
        }
    }

    /// The emails scheduled to send from `email` (`Compromised.ScheduledSend`): every one, with its recipients.
    public func scheduledSends(of email: String, in pinned: Domain? = nil) async -> Result<[MailboxSearch.Message], Problem> {
        await searchMailbox(of: email, query: Compromised.ScheduledSend.query, in: pinned, max: Compromised.ScheduledSend.cap)
    }

    public func searchMailbox(of email: String, query: String, in pinned: Domain? = nil,
                              max: Int = GamCommands.messageCap) async -> Result<[MailboxSearch.Message], Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        let read = GamCommands.searchMessages(email: email, query: query, detail: .headers, max: max)
        do {
            return .success(try MailboxSearch.messages(try await runner.run(read, as: domain, extraEnvironment: environment), argv: read.argv))
        } catch let error as GamError {
            return .failure(Problem(summary: error.message))
        } catch let incomplete as MessageCopies.Incomplete {
            return .failure(Problem(summary: incomplete.reason))
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    /// One activity log (`ActivityLogs`) for `users` (none: every account) over the last `hours`, only from `ip` when it's
    /// given, the newest `cap` per account; GAM's own words when the read fails, as when an edition doesn't keep the log.
    public func activity(_ application: ActivityLogs.Application, users: [String], hours: Int, start: String = "", end: String = "",
                         ip: String = "", events: [String] = [], cap: Int, chrome: GamCommands.ChromeMatch = .profile,
                         admin: GamCommands.AdminMatch = .actor, in domain: Domain? = nil) async -> Result<[ActivityLogs.Row], Problem> {
        do {
            let read = try GamCommands.reportActivity(application, users: users, hours: hours, start: start, end: end, ip: ip,
                                                      events: events, maxActivities: cap, chrome: chrome, admin: admin)
            // GAM reads one account after another: twenty accounts' Gmail takes far longer than one read. Parsed off the main
            // actor: a whole pull is up to hundreds of reads of a thousand events each (failure log 2026-10-23).
            let output = await readNow(read, in: domain, timeout: ActivityLogs.timeout) { $0 }
            return await Task.detached { output.map { ActivityLogs.rows($0, application: application) } }.value
        } catch GamCommands.Invalid.argument(let why) {
            return .failure(Problem(summary: "Couldn't read the \(application.name) log: \(why)."))
        } catch {
            return .failure(Problem(summary: "\(error)"))
        }
    }

    /// A Builder read (`GamCommands.catalogRead`) run now as `domain`, the tenant it was started on: GAM's output, read off the
    /// main actor as the screen shows it, or GAM's own words. As long as a log read may take: a whole-tenant `print` is slow.
    /// Recorded in `audit` once it has ended, ok or failed (plan F1, GamGUI's `catalog_read`): `command` (the catalog id),
    /// `target` (whom it was about), the domain and the rows a table had, never the output. A cancelled task records it as
    /// interrupted (no screen cancels one yet). A read the app quits during leaves no record: the app exits before this resumes.
    /// A read the log couldn't record isn't shown, as GamGUI's isn't: it says so instead.
    public func catalogRead(_ read: GamRead, command: String, target: String, in domain: Domain,
                            recordingTo audit: ReadAudit) async -> Result<CatalogResult, Problem> {
        // A read GAM would read as carrying `todrive`, in any spelling, would make a Sheet with no preview (plan F4): refused before
        // it runs, unrecorded (it ran nothing), as GamGUI's `catalog_read`. Its table goes to a Sheet from its own preview.
        guard !GamCommands.carriesToDrive(read.argv) else { return .failure(Self.carriesToDrive) }
        let output = await readNow(read, in: domain, timeout: ActivityLogs.timeout) { $0 }
        return await Task.detached {
            let shown = output.map { CatalogResult(argv: read.argv, stdout: $0) }
            let outcome: ReadAudit.Outcome = switch shown {
            case .success(let result): .read(rows: result.tableRows)
            case .failure(let problem) where problem == Self.interrupted: .interrupted
            case .failure(let problem): .failed(problem.summary)
            }
            do {
                try audit.record(command: command, target: target, argv: read.argv, domain: domain, outcome: outcome)
            } catch {
                return .failure(Problem(summary: "The read ended, but the audit log couldn't record it (\(error.localizedDescription)), "
                    + "so its result isn't shown. Check the disk has room, then run it again."))
            }
            return shown
        }.value
    }

    /// Plan F4's scope check, a read (GamGUI's `sheet_export_scopes`): may the service account act for `admin` in Drive and in
    /// Sheets? Setup's own `check serviceaccount`, narrowed to those two (`SheetExport.checked`): each scope and whether it's
    /// allowed, or nil when it couldn't be told (no admin, another exit, a row missing), which is never "allowed" (invariant 10).
    /// The app's own read, as Setup's check is: not recorded.
    public func sheetExportScopes(admin: String, in domain: Domain) async -> [String: Bool]? {
        guard !PythonText.strip(admin).isEmpty, let runner,
              let read = try? GamCommands.checkServiceAccount(admin: admin, scopes: SheetExport.scopes.map(\.scope))
        else { return nil }
        do {
            return SheetExport.checked(try await runner.run(read, as: domain, extraEnvironment: environment))
        } catch {
            return nil
        }
    }

    /// A read stopped before GAM finished: its task was cancelled (`GamRunner` throws `CancellationError`). At a quit GAM is
    /// stopped the same way, but the app exits before anyone reads this.
    public nonisolated static let interrupted = Problem(summary: ReadAudit.interrupted)

    /// GamGUI's words for a read carrying `todrive`: it isn't run.
    public nonisolated static let carriesToDrive = Problem(summary: "That read carries todrive, which would make a Google Sheet: "
        + "use Export to a Google Sheet on its table instead.")

    /// `read` run now as `pinned`, or the connected domain, parsed; GAM's own words (`GamError.message`) when it fails.
    private func readNow<T>(_ read: GamRead, in pinned: Domain? = nil, timeout: Duration = GamRunner.defaultTimeout,
                            parse: (String) -> T) async -> Result<T, Problem> {
        guard let domain = pinned ?? setup.active, let runner else { return .failure(Problem(summary: "Connect a domain on Setup first.")) }
        do {
            return Self.outcome(try await runner.run(read, as: domain, timeout: timeout, extraEnvironment: environment),
                                argv: read.argv, parse: parse)
        } catch is CancellationError {
            return .failure(Self.interrupted)
        } catch GamRunnerError.timedOut {
            return .failure(Problem(summary: GamError(exitCode: nil, stderr: "", argv: read.argv).message))
        } catch {
            return .failure(Problem(summary: SetupModel.message(for: error)))
        }
    }

    /// A finished read as a value: GAM's own words when it failed, and never a read cut off at the runner's cap taken as
    /// whole (its oldest rows, and a half-written last one, would pass as all there is; review 2026-10-19).
    static func outcome<T>(_ result: GamResult, argv: [String], parse: (String) -> T) -> Result<T, Problem> {
        guard result.exitCode == 0 else {
            return .failure(Problem(summary: GamError(exitCode: result.exitCode, stderr: result.stderr, argv: argv).message))
        }
        guard !result.stdoutTruncated else {
            return .failure(Problem(summary: "GAM printed more than \(GamRunner.outputCap / 1_048_576) MiB, so this wasn't all read. "
                + "Read fewer accounts or a shorter window."))
        }
        return .success(parse(result.stdout))
    }

    /// A read's outcome as a value, with any error worded for the screen.
    private static func result(_ body: () async throws -> String) async -> Result<String, Problem> {
        do {
            return .success(try await body())
        } catch let problem as Problem {
            return .failure(problem)
        } catch {
            return .failure(Problem(summary: "A read failed (\(type(of: error)))."))
        }
    }

    /// One account as the directory has it now (`info user`), read fresh on `domain`, never another tenant's: an
    /// alias reads as the account that owns it. Offboarding's run checks with it that the two accounts are still
    /// what its preview showed.
    public func account(_ email: String, in domain: Domain, fields: [String] = []) async throws -> GamUser {
        guard let runner else { throw Problem(summary: "This build has no GAM.") }
        return GamUser(record: GamOutput.one(try await Self.read(GamCommands.infoUser(email: email, fields: fields), with: runner,
                                                                 as: domain, environment)))
    }

    /// The person's phones as Google has them now, on the connected tenant (the executor has already held a run to the
    /// tenant its preview was made on). Edit Phone's run checks with it that the list it sends back is still theirs: a
    /// phone added since the directory was read (the Admin console, the person) would otherwise be deleted.
    public func phones(of email: String) async throws -> [GamUser.Phone] {
        guard let domain = setup.active else { throw Problem(summary: "Connect a domain on Setup first.") }
        return try await account(email, in: domain, fields: ["phones"]).phones
    }

    private static func read(_ read: GamRead, with runner: AuthenticatedRunner, as domain: Domain,
                             _ environment: [String: String]) async throws -> String {
        let result = try await runner.run(read, as: domain, extraEnvironment: environment)
        guard result.exitCode == 0 else {
            let error = GamError(exitCode: result.exitCode, stderr: result.stderr, argv: read.argv)
            throw Problem(summary: "\(error.message) \(error.remediation)")
        }
        return result.stdout
    }

    /// GamGUI's `list_user_groups`: the `email` column, where it holds an address.
    static func groups(from stdout: String) -> [String] {
        GamOutput.records(stdout).compactMap { $0["email"]?.string }.filter { $0.contains("@") }
    }

    /// GamGUI's `list_delegates`: `delegateAddress`, `delegate` or `Delegate Address`, whichever GAM printed.
    static func delegates(from stdout: String) -> [String] {
        GamOutput.records(stdout).compactMap { record in
            ["delegateAddress", "delegate", "Delegate Address"].lazy.compactMap { record[$0]?.string }.first { !$0.isEmpty }
        }
    }
}
