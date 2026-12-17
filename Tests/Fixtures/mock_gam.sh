#!/bin/sh
# Mock `gam` binary for offline tests. Behavior is driven by the argument vector and env vars set by
# the test:
#   GAM_MOCK_FIXTURES  - directory holding the *.json fixtures to echo back
#   GAM_MOCK_REFRESH   - if set, simulate an OAuth token refresh by rewriting oauth2.txt in GAMCFGDIR
#   GAM_MOCK_ARGV_LOG  - if set, append every invocation's argv to this file (tests/helpers.py reads it)
#   GAM_MOCK_STATE     - if set, a directory where the mock keeps settings between calls the way GAM
#                        merges into them (`vacation`, `signature`; the `gam_state` fixture), and the
#                        accounts `create user` made (`created`). A number in its
#                        `new_account_lag` file makes each account `create user` makes "still being set
#                        up by Google" for that many per-user calls (signature, calendar subscribe, task
#                        list), each failing as it did live — see still_provisioning. (A file, not an env
#                        var: the runner passes gam only an allowlisted environment.)
#
# The mock must fail the way real GAM fails: one more permissive than GAM turns a live break into a
# green test (CLAUDE.md, "the mock lies"). So:
#   - every call except `version` must find the credentials materialized in $GAMCFGDIR;
#   - each write the app issues has a STRICT handler accepting only the argv shape the vendored grammar
#     (gamgui/resources/gam7/GamCommands.txt) allows for it, and failing a malformed one the way GAM
#     does a usage error (echo the command, "ERROR: ...", GAM's two "Help:" lines, exit 2);
#   - anything unhandled FAILS. Add a handler for a new command; never make the catch-all succeed.
# Failure triggers, by argument substring: *missing*/*nonexistent* -> "Does not exist" for the user,
# group, calendar, event or delegate (on `create user`'s org unit, GAM's "Invalid Organizational Unit");
# *exists* -> GAM's "Create Failed: Duplicate" on create, and "already exists" on a delegate add;
# plus USERLIMIT (no license left for a new account), SENDFAIL, SUBFAIL, CONFLICT409,
# FAILME, OWNACL, SWEEPFAIL, SWEEPBENIGN, SWEEPMIXED, SWEEPSLOW, SIGNOUTFAIL, INFOREFUSED (see each handler). The stderr wording
# and exit codes are GAM7's shape (2 usage error, 50 action failed, 51 action not performed, 56 does
# not exist) written from its source conventions, not captured from a tenant — only a live capture
# (plan Phase 8) proves them.
#
# The per-user reads (info user, show vacation/signature, print delegates, print groups member) answer for
# THAT user: each fixture user (mock_gam/print_users.json) has different data, and an address that isn't a
# user fails as GAM fails. Answering Alice's data for anyone let five wrong-target reads pass the whole
# suite (failure-log 2026-09-23).

set -eu

if [ -n "${GAM_MOCK_ARGV_LOG:-}" ]; then
  # NUL-separated (argv can't contain NUL): the arg count, then each arg.
  printf '%s\0' "$#" "$@" >> "$GAM_MOCK_ARGV_LOG"
fi

ARGS="$*"

# GAM 7.56.00's main() refuses an argument wrapped in curly (smart) quotes, or opening one it never closes, before it reads
# gam.cfg or does anything (findCurlyQuotedArgument; “ and ‘ close with ” and ’, which also close themselves). A value that
# only contains a quotation passes. USAGE_ERROR_RC, nothing on stdout.
for a in "$@"; do
  case "$a" in “*) c='”' ;; ”*) c='”' ;; ‘*) c='’' ;; ’*) c='’' ;; *) continue ;; esac
  case "$a" in “*) rest="${a#“}" ;; ”*) rest="${a#”}" ;; ‘*) rest="${a#‘}" ;; ’*) rest="${a#’}" ;; esac
  case "$a" in *”|*’) bad=1 ;; *) case "$rest" in *"$c"*) bad=0 ;; *) bad=1 ;; esac ;; esac
  if [ "$bad" = 1 ]; then
    printf 'ERROR: The argument >>>%s<<< is quoted with curly (smart) quotes, which are not recognized as quotes; retype them as straight quotes " or '"'"'\n' "$a" 1>&2
    exit 2
  fi
done

usage_error() {  # GAM's usage error (usageErrorExit, 7.51.00): the command line, the reason, where help is; USAGE_ERROR_RC
  printf 'Command: gam %s\n\nERROR: %s\n' "$ARGS" "$1" 1>&2
  printf 'Help: Syntax in file %s/GamCommands.txt\nHelp: Documentation is at https://github.com/GAM-team/GAM/wiki\n' \
    "$(dirname "$0")" 1>&2
  exit 2
}
missing_arg() { usage_error "Missing argument: Expected <$1>"; }
empty_arg() { usage_error "Empty argument: Expected <Non-empty $1>"; }
invalid_arg() { usage_error "Invalid argument: $1"; }
invalid_choice() { usage_error "Invalid choice ($1): Expected <$2>"; }
does_not_exist() {  # <entity> <name>; ENTITY_DOES_NOT_EXIST_RC
  printf '%s: %s, Does not exist\n' "$1" "$2" 1>&2
  exit 56
}
does_not_exist_exit() {  # <entity> <name>: a lookup that ends the command (entityDoesNotExistExit): the command
  # line first, as a usage error has it (the bad argument's >>>marking<<< isn't modelled), then the error
  printf 'Command: gam %s\n\nERROR: %s: %s, Does not exist\n' "$ARGS" "$1" "$2" 1>&2
  exit 56
}
check_exists() {  # <entity> <name>: the *missing*/*nonexistent* trigger
  case "$2" in *missing*|*nonexistent*) does_not_exist "$1" "$2" ;; esac
}

in_directory() { grep -qF "\"primaryEmail\": \"$1\"" "$GAM_MOCK_FIXTURES/print_users.json"; }
# A directory user, or an account `create user` made while the mock keeps state: GAM can act as either.
known_user() { in_directory "$1" || { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/created/$1" ]; }; }
# The record `info user <addr>` prints, by the lowercased address: an alias resolves to the account that owns it
# (Alice's a.anders@ and alice@alias.example.net), as the Directory API does; an account `create user` made while the
# mock keeps state, or a SIGNOUTFAIL trigger (an account Google refuses to sign out), is a record of its own, with an
# account ID. Empty for no such user.
user_record() {
  minimal() { printf '{"id": "1000%s", "primaryEmail": "%s", "suspended": false}\n' "$(printf '%s' "$1" | cksum | cut -d' ' -f1)" "$1"; }
  case "$1" in
    *signoutfail*) minimal "$1" ;;
    alice@example.com|a.anders@example.com|alice@alias.example.net) cat "$GAM_MOCK_FIXTURES/info_user.json" ;;
    bob@example.com)   cat "$GAM_MOCK_FIXTURES/info_user_suspended.json" ;;
    carol@example.com) cat "$GAM_MOCK_FIXTURES/info_user_carol.json" ;;   # her recovery details (the compromised check)
    *) grep -F "\"primaryEmail\": \"$1\"" "$GAM_MOCK_FIXTURES/print_users.json" \
         || { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/created/$1" ] && minimal "$1"; } ;;
  esac | {
    # GAM_MOCK_STATE/reassigned/<address> holds the account ID the address belongs to now: another account has it since.
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/reassigned/$1" ]; then
      sed -E "s/\"id\": \"[0-9]+\"/\"id\": \"$(cat "$GAM_MOCK_STATE/reassigned/$1")\"/"
    else
      cat
    fi
  }
}
# No such user, as GAM's entityUnknownWarning says it: "Does not exist" (56) in the domain, "Service not applicable/Does
# not exist" (73, glmsgs.py:508)
# outside it (example.com), as the report and token handlers below.
no_such_user() {  # <address as given>
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    *@example.com) does_not_exist "User" "$1" ;;
    *) printf 'User: %s, Service not applicable/Does not exist\n' "$1" 1>&2; exit 73 ;;
  esac
}
# A write that names a user (`update user`, `delete user`, `signout`, `deprovision`) fails for an address that's no
# user's, as GAM does and as `info user` here says: they once took any address but the *missing*/*nonexistent*
# trigger, so a test could suspend an account `info user` called nonexistent (review 2026-10-28). INFOREFUSED stands for
# an account whose read Google refuses, so a write to it passes.
check_user() {  # <address>
  check_exists "User" "$1"
  a=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$a" in *inforefused*) return 0 ;; esac
  [ -n "$(user_record "$a")" ] || no_such_user "$1"
}
# A per-user Gmail/Calendar command acts AS the user, so GAM first needs a token for that address. For
# one that isn't a user the token request fails, and GAM reports the token endpoint's words against it
# (handleOAuthTokenError -> entityActionFailedWarning, ACTION_FAILED_RC; read from the vendored build).
# The error is a SOFT one in a per-account print loop (handleOAuthTokenError(e, softErrors=True): the warning, rc 50,
# `continue`), so a print read whose loop ends in csvPF.writeCSVfile still writes its titles: <titles>, when given, is that
# header on stdout (printShowDelegates, printShowForward, printShowForwardingAddresses and printShowSendAs at 7.52.04). With
# todrive that header is what GAM uploads: a Sheet of headers only, its link, exit 50.
not_a_user() {  # <address> <Show|Print> [<titles>]
  printf 'User: %s, User:, %s Failed: invalid_grant: Invalid email or User ID\n' "$1" "$2" 1>&2
  if [ -n "${3:-}" ]; then printf '%s\n' "$3"; fi
  exit 50
}
# GAM 7.48.30's form of the same refusal (handleOAuthTokenError -> entityActionFailedWarning([USER, x, USER, None]) as
# formatKeyValueList joins it), seen live for a set on 2026-09-30 (onboarding.json): "User: x, User Set Failed: ...".
# not_a_user's "User:, " form is older and still used by the handlers before the Phishing screen's (a follow-up).
token_refused() {  # <address> <Action>
  printf 'User: %s, User %s Failed: invalid_grant: Invalid email or User ID\n' "$1" "$2" 1>&2
  exit 50
}
# GAM_MOCK_STATE/quiet/<user>: a refresh error handleOAuthTokenError drops without a word (REFRESH_PERM_ERRORS, softErrors), so
# buildGAPIServiceObject returns no service and each per-user read does `if not gmail: continue`: exit 0, no row, the titles alone.
is_quiet() { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/quiet/$1" ]; }
need_user() {  # <address> <Show|Print> [<titles>]: a fixture-directory user, or one the mock keeps state for
  in_directory "$1" && return 0
  if [ -n "${GAM_MOCK_STATE:-}" ] && { [ -e "$GAM_MOCK_STATE/vacation/$1" ] || [ -e "$GAM_MOCK_STATE/delegates/$1" ]; }; then
    return 0
  fi
  not_a_user "$1" "$2" "${3:-}"
}
# A just-created account Google hasn't finished setting up. Live, 2026-09-30, a signature set 1 s after
# `create user` failed "User: x, User Set Failed: access_denied: Requested client not authorized"
# (exit 50) and a calendar subscribe 7 s after it "User: x, Calendar Service/App not enabled" (exit
# 73); both succeed once Google catches up. `create user` arms $GAM_MOCK_STATE/new_account_lag of them.
still_provisioning() {  # <user>: true, one fewer left, while the account is still being set up
  f="${GAM_MOCK_STATE:-}/provisioning/$1"
  { [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$f" ]; } || return 1
  n=$(cat "$f")
  if [ "$n" -le 1 ]; then rm -f "$f"; else echo $((n - 1)) > "$f"; fi
  return 0
}
not_ready_token() {  # <user> <Entity Action>: Google won't issue a token to act as the new account yet
  printf 'User: %s, %s Failed: access_denied: Requested client not authorized\n' "$1" "$2" 1>&2
  exit 50
}
canned_delegates() {  # <user>: each fixture user's own mail delegates, one per line
  case "$1" in
    alice@example.com) printf 'assistant@example.com\nbackup@example.com\n' ;;
    carol@example.com) printf 'helpdesk@example.com\n' ;;
  esac
}
delegates_of() {  # <user>: the current list — with GAM_MOCK_STATE, the stored one once a write touched it
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/delegates/$1" ]; then
    cat "$GAM_MOCK_STATE/delegates/$1"
  else
    canned_delegates "$1"
  fi
}
has_delegate() { delegates_of "$1" | grep -qixF -- "$2"; }   # Gmail compares addresses case-insensitively
# GAM's CSV (failure-log 2026-10-10, "GAM's CSV escapes"). GAM 7.48.22 writes every CSV with CPython 3.14's
# csv module in setDialect's dialect (gam/__init__.py:8830-8839): comma, double quote, quotes doubled, a
# backslash escape (csv_output_no_escape_char is off by default), QUOTE_MINIMAL, rows ending in "\n". So a
# backslash in a value is doubled, and a value holding a comma, a quote, a CR or a LF is quoted, its quotes doubled and
# its line breaks written as they are (CPython's join_append_data: a line break sets `quoted`, a backslash is escaped and
# doesn't). Only a stored signature (`print signature`) holds a line break here: a JSON cell never does. The `.` rides
# through sed so `$(…)` keeps the value's own trailing line breaks.
CR=$(printf '\r')
gam_cell() {  # <value>: one CSV field as GAM writes it
  escaped=$(printf '%s.' "$1" | LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"/""/g'); escaped=${escaped%.}
  case "$1" in *[,\"]*|*"$CR"*|*'
'*) printf '"%s"' "$escaped" ;; *) printf '%s' "$escaped" ;; esac
}
gam_row() {  # <value>...: one CSV row as GAM writes it
  separator=""
  for value in "$@"; do printf '%s' "$separator"; gam_cell "$value"; separator=","; done
  printf '\n'
}
# `print … formatjson` (GAM's SetJSONTitles): a header of the key columns and `JSON`, then per record its
# key values and the record as GAM prints it, json.dumps(…, ensure_ascii=False, sort_keys=True). The data
# files hold one record per line in exactly that form (scripts/gen_fixtures.py refuses one that isn't, and
# any formatjson output whose bytes differ from Python's csv writer in GAM's dialect).
json_text() {  # <key> <json line>: a top-level string value holding no quote or backslash (an address, an ID)
  found=$(printf '%s' "$2" | sed -n "s/.*\"$1\": \"\([^\"\\\\]*\)\".*/\1/p")
  [ -n "$found" ] || { echo "ERROR: mock: no $1 in a data line" 1>&2; exit 2; }
  printf '%s' "$found"
}
json_opt() {  # <key> <json line>: a top-level string value, or "" when the record has none
  printf '%s' "$2" | sed -n "s/.*\"$1\": \"\([^\"\\\\]*\)\".*/\1/p"
}
print_formatjson() {  # <key column> <data file>: every record in the file
  echo "$1,JSON"
  while IFS= read -r record; do gam_row "$(json_text "$1" "$record")" "$record"; done < "$GAM_MOCK_FIXTURES/$2"
}
not_modelled() { echo "ERROR: mock: $1 isn't modelled" 1>&2; exit 2; }
# A delegated scope the simulated tenant has NOT authorized for the service account: listed, one per line, in
# GAM_MOCK_STATE/dwd_missing. Both `check serviceaccount` and a todrive upload read it, so they agree as on a tenant.
dwd_missing() { [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/dwd_missing" ] && grep -qxF -- "$1" "$GAM_MOCK_STATE/dwd_missing"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
# The tenant's groups, in the order GAM lists them (by address), and their members: mock_gam/groups.json
# and group_members.json. One data set for every group read, held together by MockGroupsTests: each count
# is its member list's length, and each directory user's `print groups member` names exactly the groups
# listing them (alice: sales, staff; bob: staff; carol: it; dana: none). allhands' twelve members aren't in
# the mock's directory, so `print groups member` refuses them. Members cover every role, a nested GROUP (its
# address only; GAM doesn't expand it without `recursive`), a suspended USER, and the CUSTOMER row (everyone
# in the organization), which has no address (shapes approximate: not captured from a tenant). With
# GAM_MOCK_STATE, a group a write changed keeps its new list in $GAM_MOCK_STATE/groups/<group>, and every
# group read (its members, a person's groups, the list's counts) follows it.
is_group() {  # <address>, already lowercased
  grep -qF "\"email\": \"$1\", " "$GAM_MOCK_FIXTURES/groups.json"
}
members_of() {  # <group, lowercased>: its member records, one per line, as a write left them
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/groups/$1" ]; then
    cat "$GAM_MOCK_STATE/groups/$1"
  else
    grep -F "\"group\": \"$1\", " "$GAM_MOCK_FIXTURES/group_members.json" || true
  fi
}
member_record() { members_of "$1" | grep -F "\"email\": \"$2\", " || true; }   # <group> <member>, lowercased
# The tenant's own domains (mock_gam/domains.json): its primary, a secondary, and a domain alias.
tenant_domain() {  # <domain, lowercased>
  grep -qF -e "\"domainName\": \"$1\"" -e "\"domainAliasName\": \"$1\"" "$GAM_MOCK_FIXTURES/domains.json"
}
# `todrive <ToDriveAttribute>*` (grammar 657) after a print/report read: only the shape the app emits
# (GamCommands.todriveArgs, GamGUI's todrive_args) — `todrive [tdtitle <String>] tdnobrowser true tdnoemail true`, in
# that order, last on the line. GAM (CSVPrintFile.GetTodriveParameters at 7.52.04) reads tdtitle with minLen=0, so an
# empty title is taken; tdnobrowser and tdnoemail with getBoolean. No tduser, tdshare, tdalert or tdnotify: the app never
# sends them, and GAM would take each, so the mock is the stricter (anything else is refused, as GAM never would).
todrive_tail() {
  if [ "${1:-}" = "tdtitle" ]; then need_value $# "String"; shift 2; fi
  [ "${1:-}" = "tdnobrowser" ] || invalid_arg "${1:-todrive}"
  [ "${2:-}" = "true" ] || invalid_arg "${2:-tdnobrowser}"
  [ "${3:-}" = "tdnoemail" ] || invalid_arg "${3:-tdnobrowser}"
  [ "${4:-}" = "true" ] || invalid_arg "${4:-tdnoemail}"
  [ $# -eq 4 ] || invalid_arg "$5"
}
# GAM's writeCSVToDrive (7.52.04), after the read wrote its table: the CSV goes to a new file in the admin's Drive
# (_getAdminEmail: the token's address), made by the service account acting as the admin. Its Drive token refused ->
# "User: <admin>, Drive API v3 Service/App not enabled" (handleOAuthTokenError -> userServiceNotEnabledWarning, API.DRIVE3's
# name), 73, nothing made. GAM_MOCK_STATE/drive_full: files.create refused (storageQuotaExceeded) -> entityActionFailedWarning
# after Act.Set(Act.CREATE): "Drive Folder: root, Create Failed: <Google's words>" (Act.Failed is "<action> Failed"), 50,
# nothing made; the words after it are Google's, approximate here. Then the file is made (a Sheet, converted from the CSV),
# and finished through the Sheets API: its token refused -> "User: <admin>, Sheets API Service/App not enabled", 73, the
# file made and its link never printed; GAM_MOCK_STATE/sheets_fail: the token had but spreadsheets.get refused ->
# todriveCSVErrorExit, "ERROR: User: <admin>, Drive File ID: <id>, Not Created: <why>" (Act.NotPerformed of CREATE), 50,
# the file made. Otherwise "Data uploaded to Drive File:" and the file's webViewLink on stdout (printKeyValueList), and the
# read's own exit code stands (setSysExitRC: the last code set; a warning exit uploads all the same). The CSV is never
# printed. Each file made is a line in GAM_MOCK_STATE/drive_files: <id> TAB <title> TAB <rows>.
todrive_upload() {  # <read exit code> <admin> <title> <the read's CSV>
  if dwd_missing "https://www.googleapis.com/auth/drive"; then
    printf 'User: %s, Drive API v3 Service/App not enabled\n' "$2" 1>&2
    exit 73
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/drive_full" ]; then
    printf "Drive Folder: root, Create Failed: The user's Drive storage quota has been exceeded.\n" 1>&2
    exit 50
  fi
  td_name=${3:-example.com - mock}
  td_id="1MockSheet$(printf '%s' "$td_name" | cksum | cut -d' ' -f1)"
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    printf '%s\t%s\t%s\n' "$td_id" "$td_name" "$(($(printf '%s\n' "$4" | wc -l) - 1))" >> "$GAM_MOCK_STATE/drive_files"
  fi
  if dwd_missing "https://www.googleapis.com/auth/spreadsheets"; then
    printf 'User: %s, Sheets API Service/App not enabled\n' "$2" 1>&2
    exit 73
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/sheets_fail" ]; then
    printf '\nERROR: User: %s, Drive File ID: %s, Not Created: Requested entity was not found.\n' "$2" "$td_id" 1>&2
    exit 50
  fi
  printf 'Data uploaded to Drive File:\nhttps://docs.google.com/spreadsheets/d/%s/edit?usp=drivesdk\n' "$td_id"
  exit "$1"
}

is_bool() { case "${1:-}" in true|on|yes|enabled|1|false|off|no|disabled|0) return 0 ;; esac; return 1; }
bool_word() { case "$1" in true|on|yes|enabled|1) echo True ;; *) echo False ;; esac; }   # as GAM shows it
need_bool() {
  [ -n "${1:-}" ] || missing_arg "Boolean"
  is_bool "$1" || invalid_choice "$1" "true|on|yes|enabled|1|false|off|no|disabled|0"
}
need_value() { [ "$1" -ge 2 ] || missing_arg "$2"; }  # <remaining-arg-count> <what>: a keyword's value
code_points() { printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | wc -c | tr -d ' '; }  # Python's len() of UTF-8 text
need_date() {  # <Date> ::= YYYY-MM-DD | (+|-)N(d|w|y) | never | today
  case "${1:-}" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]|[+-][0-9]*[dwy]|never|today) ;;
    "") missing_arg "Date" ;;
    *) usage_error "Invalid date ($1): Expected <YYYY-MM-DD>" ;;
  esac
}
ACL_ROLES="editor|freebusy|freebusyreader|owner|reader|writer|writerwithoutprivateaccess|none"
is_acl_role() { case "${1:-}" in editor|freebusy|freebusyreader|owner|reader|writer|writerwithoutprivateaccess|none) return 0 ;; esac; return 1; }
need_acl_role() {
  [ -n "${1:-}" ] || missing_arg "CalendarACLRole"
  is_acl_role "$1" || invalid_choice "$1" "$ACL_ROLES"
}
# [sendnotifications <Boolean>] — the only thing an ACL add may carry after its scope.
acl_notify_tail() {
  if [ $# -eq 0 ]; then return 0; fi
  [ "$1" = "sendnotifications" ] || invalid_arg "$1"
  need_bool "${2:-}"
  [ $# -eq 2 ] || invalid_arg "$3"
}

case "${1:-}" in
  version)
    echo "GAM 7.56.00 - mock"
    # As the real build does in a fresh config directory: its config line, then the cache it created.
    if [ -n "${GAMCFGDIR:-}" ]; then
      printf 'Config File: %s/gam.cfg, Section: DEFAULT\nCreated: %s/gamcache\n' "$GAMCFGDIR" "$GAMCFGDIR"
    fi
    exit 0
    ;;
esac

# Every other call is authenticated: GamGUI must have materialized the Keychain credentials into a
# private per-call GAMCFGDIR (never ~/.gam), and GAM can't act without its credential files. The exit
# codes are the build's (OAUTH2SERVICE_JSON_REQUIRED_RC and OAUTH2_TXT_REQUIRED_RC, both 16; they were
# once a guessed 12); the wording is approximate.
if [ -z "${GAMCFGDIR:-}" ]; then
  echo "ERROR: mock: GAMCFGDIR is not set - an authenticated call escaped the ephemeral config" 1>&2
  exit 2
fi
if [ ! -s "$GAMCFGDIR/oauth2service.json" ]; then
  printf 'ERROR: Service Account OAuth2 File: %s, Does not exist\n' "$GAMCFGDIR/oauth2service.json" 1>&2
  exit 16
fi
if [ ! -s "$GAMCFGDIR/oauth2.txt" ]; then
  printf 'ERROR: Client OAuth2 File: %s, Does not exist\nPlease run: gam oauth create\n' "$GAMCFGDIR/oauth2.txt" 1>&2
  exit 16
fi
# Real GAM, handed a fresh GAMCFGDIR, creates its cache and config there and says so on STDOUT, before
# any output (checked against the 7.48.22 build). A reader that doesn't drop these lines parses them as
# data: the first live directory load would have read the banner as its CSV header (PR #8's review).
printf 'Created: %s/gamcache\nConfig File: %s/gam.cfg, Initialized\n' "$GAMCFGDIR" "$GAMCFGDIR"
# GAM rewrites oauth2.txt whenever it refreshes the access token, on any authenticated call.
if [ -n "${GAM_MOCK_REFRESH:-}" ]; then
  printf 'refreshed-token-payload\n' > "$GAMCFGDIR/oauth2.txt"
fi

case "${1:-}" in
  MOCKFAIL)
    # MOCKFAIL <kind> -> emit a representative stderr line and exit non-zero.
    case "${2:-unknown}" in
      notfound) echo "ERROR: 404: Entity User does not exist - notFound" 1>&2 ;;
      scope)    echo "ERROR: 403: Request had insufficient authentication scopes" 1>&2 ;;
      rate)     echo "ERROR: 429: userRateLimitExceeded - rate limit" 1>&2 ;;
      auth)     echo "ERROR: invalid_grant: Token has been expired or revoked" 1>&2 ;;
      *)        echo "ERROR: something unexpected happened" 1>&2 ;;
    esac
    exit 1
    ;;
  MOCKSLEEP)
    # MOCKSLEEP <seconds> [pidfile] -> a call that hangs (a stalled API request), so the runner's
    # timeout/kill path runs. exec keeps this PID, so the pidfile names the process that must die.
    if [ -n "${3:-}" ]; then echo "$$" > "$3"; fi
    exec sleep "${2:-30}"
    ;;
esac

# A read may end in `todrive …` (the Builder's export to a Sheet, plan F4). Only a print/report read takes it — the
# grammar's info/show/check lines have none, and the `info user`/`check serviceaccount` handlers ignore trailing words, so
# it is refused here. Check its attributes, run the read as without them, then do what GAM does with its table
# (todrive_upload): the CSV is uploaded, never printed. A read that stopped before writing its table (nothing on stdout)
# uploads nothing and exits as it did. A write is left to its strict handler.
case "${1:-}:${3:-}" in
  # An entity's `list` (_doList, 7.52.04) takes todrive right after `list` and writes its CSV as a print does; the top-level
  # `gam list [todrive …] <EntityList>` takes it only before its entity list, so one after it is GAM's extraneous argument.
  print:*|report:*|*:print|*:list) td_read=print ;;
  list:*) [ "${2:-}" = todrive ] && not_modelled "list todrive before its entity list"; td_read=extra ;;
  info:*|*:show|*:check) td_read=other ;;
  *) td_read="" ;;
esac
if [ -n "$td_read" ]; then
  td=0; i=0
  for a in "$@"; do i=$((i + 1)); if [ "$a" = "todrive" ]; then td=$i; break; fi; done
  if [ "$td" -gt 0 ]; then
    case "$td_read" in
      print) ;;
      # checkForExtraneousArguments: ARGUMENT_ERROR_NAMES[ARGUMENT_EXTRANEOUS], plural while more than `todrive` is left
      # (MultipleArgumentsRemaining; glclargs.py, 7.52.04).
      extra) if [ $(( $# - td )) -ge 1 ]; then usage_error "Extra arguments"; else usage_error "Extra argument"; fi ;;
      *) invalid_arg todrive ;;
    esac
    ( shift "$td"; todrive_tail "$@" ) || exit $?
    # Whose Drive: the admin the token names, as GAM names it: GetTodriveParameters (run as the arguments are read, before the
    # read) replaces it with checkUserExists' primaryEmail, so an alias in the token is its account's primary address in every
    # upload line. An address no account has is invalidTodriveUserExit, a usage error before anything runs.
    td_token=$(sed -n 's/.*"email": *"\([^"]*\)".*/\1/p' "$GAMCFGDIR/oauth2.txt" | head -n 1)
    td_record=$(user_record "$(lower "$td_token")")
    [ -n "$td_record" ] || usage_error "Invalid User: Config File: $GAMCFGDIR/gam.cfg, Item: todrive_user, Value: $td_token, Not Found"
    td_admin=$(json_text primaryEmail "$td_record")
    i=0; td_title=""; prev=""
    for a in "$@"; do   # keep the words before `todrive` (the list was expanded before the loop)
      i=$((i + 1))
      [ "$i" -gt 1 ] || set --
      if [ "$i" -eq $((td + 2)) ] && [ "$prev" = tdtitle ]; then td_title=$a; fi
      prev=$a
      [ "$i" -ge "$td" ] || set -- "$@" "$a"
    done
    # The read itself, as a call of its own (not logged twice: the argv log holds the call the app made). `|| …`: under
    # set -eu a failed $(...) assignment exits the mock, and GAM uploads a table its read printed before a warning exit (the
    # code stands); grep -v finding no line is no failure either.
    td_rc=0; td_csv=$(GAM_MOCK_ARGV_LOG='' "$0" "$@") || td_rc=$?
    td_csv=$(printf '%s\n' "$td_csv" | grep -v -F -- "$GAMCFGDIR") || true   # its own config banner: printed once, above
    [ -n "$td_csv" ] || exit "$td_rc"
    todrive_upload "$td_rc" "$td_admin" "$td_title" "$td_csv"
  fi
fi

# `gam user <email> list` (_doList, 7.52.04: CSVPrintFile('Entity'), a row per entity, normalizeEmailAddressOrUID's address):
# `Entity` and the user's address, lowercased. Only the bare form the app can export: `data`/`delimiter` aren't modelled.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "list" ]; then
  [ $# -eq 3 ] || not_modelled "user list with $4"
  printf 'Entity\n%s\n' "$(lower "$2")"
  exit 0
fi

# Read commands -> the matching fixture, as GAM prints it.
# `gam print users [query <QueryUser>] fields <UserFieldNameList> formatjson` -> GAM's CSV: a `primaryEmail`
# and a `JSON` column per user (gam/__init__.py:48707-48716, header :49045-49058). Every user in
# mock_gam/print_users.json, whatever the query (approximate: GAM asks Google for only the users the query matches).
# The Directory API returns only the fields asked for and GAM adds no `id` of its own (doPrintUsers asks for
# `users(<fields>)`, 7.52.04 :49533): a read whose fields don't name `id` gets none. Every record once came whole, and
# the Classroom owners matched on an `id` the directory read never asked for (failure log 2026-11-21, the read without
# `id`; GamGUI's 2026-11-19). Only `id` is dropped: other fields not asked for still come back (approximate). Without
# fields GAM asks for `primaryEmail` alone, without formatjson it flattens each user into columns, and quotechar
# changes the CSV itself: each is refused rather than answered in a guessed shape, as is any other option of the
# grammar's (`gam print users`), none of which the app sends.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "users" ]; then
  shift 2; fj=""; named=""
  while [ $# -gt 0 ]; do
    case "$1" in
      query) need_value $# "QueryUser"; shift 2 ;;
      fields) need_value $# "UserFieldNameList"; [ -n "$2" ] || empty_arg "UserFieldNameList"; named=$2; shift 2 ;;
      formatjson) fj=1; shift ;;
      *) not_modelled "print users with $1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print users without formatjson"
  [ -n "$named" ] || not_modelled "print users without fields"
  # GAM_MOCK_STATE/directory_fails: Google refused a page part way through the list. doPrintUsers catches invalidInput
  # (and invalidOrgunit, domainNotFound) around callGAPIpages, warns (entityActionFailedWarning: ACTION_FAILED_RC, 50) and
  # carries on, and writeCSVfile writes the rows it had: a partial table and exit 50, never the directory (7.52.04
  # :49575-49588). The stderr wording is approximate. GamGUI's handler at 086d2f8; here the first row keeps its `id`, which
  # the app's directory read names.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/directory_fails" ]; then
    echo "primaryEmail,JSON"
    pu_first=$(head -n 1 "$GAM_MOCK_FIXTURES/print_users.json")
    gam_row "$(json_text primaryEmail "$pu_first")" "$pu_first"
    printf 'User: , Print Failed: Invalid Input\n' 1>&2
    exit 50
  fi
  # The names as GAM's _getFieldsList reads them: lowercased, `_` dropped, split at commas and white space.
  case " $(lower "$named" | tr -d '_' | tr ',\t\n\r' '    ') " in
    *" id "*) print_formatjson primaryEmail print_users.json ;;
    *)
      echo "primaryEmail,JSON"
      while IFS= read -r record; do
        record=$(printf '%s\n' "$record" | sed 's/"id": "[^"]*", //')
        gam_row "$(json_text primaryEmail "$record")" "$record"
      done < "$GAM_MOCK_FIXTURES/print_users.json"
      ;;
  esac
  exit 0
fi

# Google Classroom, read only (plan 2026-11-11 C1), as the vendored 7.51.00 build's doPrintCourses, doPrintCourseParticipants
# and _getCoursesInfo print it — read from the build, never seen on a tenant (the operator has no Education domain).
# GAM reads Classroom with the ADMIN token (buildGAPIObject): one without a Classroom scope exits NO_SCOPES_FOR_API_RC (15),
# modelled by $GAM_MOCK_STATE/noclassroom. A course, teacher or student Classroom can't find is a per-entity warning and
# ENTITY_DOES_NOT_EXIST_RC (56). `print courses … formatjson` is `id,JSON`, the record's keys sorted; `print
# course-participants … formatjson` one row per class, `courseId,courseName` then a `JSON-teachers` and/or `JSON-students`
# list. Data: courses.json (one record a line, ownerEmail in each) and course_participants.tsv (id, name, teachers, students).
classroom_token() {
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/noclassroom" ]; then
    printf '\nERROR: There are no scopes authorized for the API(s): Classroom API\n' 1>&2
    exit 15
  fi
  # GAM answering nothing at all, exit 0 (as a refused token refresh does elsewhere): the app must not read it as no classes.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/classroom_silent" ]; then exit 0; fi
}
course_participants_row() {  # <course id>: its row, the ID matched whole (a substring once answered course 1 with 500000000001)
  case "$1" in ''|*[!0-9]*) return 0 ;; esac
  grep "^$1$(printf '\t')" "$GAM_MOCK_FIXTURES/course_participants.tsv" | head -1
}
classroom_knows() { known_user "$1" || grep -qF "\"emailAddress\": \"$1\"" "$GAM_MOCK_FIXTURES/course_participants.tsv"; }
course_has() {  # <course id> <teachers|students> <address>
  cp_column=3; [ "$2" = students ] && cp_column=4
  course_participants_row "$1" | cut -f "$cp_column" | grep -qF "\"emailAddress\": \"$3\""
}
if [ "${1:-}" = "print" ] && [ "${2:-}" = "courses" ]; then
  shift 2
  ids=""; teacher=""; student=""; states=""; owneremail=0; fj=0; aliases=0; show=none; counts=0
  while [ $# -gt 0 ]; do
    case "$1" in
      course|class) need_value $# "CourseEntity"; [ -n "$2" ] || empty_arg "CourseEntity"; ids="$ids $2"; shift 2 ;;
      teacher|student)
        need_value $# "UserItem"; [ -n "$2" ] || empty_arg "UserItem"
        if [ "$1" = teacher ]; then teacher=$(lower "$2"); else student=$(lower "$2"); fi
        shift 2 ;;
      states)
        need_value $# "CourseStateList"; [ -n "$2" ] || empty_arg "CourseStateList"
        # <CourseStateList> ::= all|"<CourseState>(,<CourseState>)*": `all` only on its own.
        if [ "$(lower "$2")" != all ]; then
          for s in $(printf '%s' "$2" | tr ',' ' '); do
            case "$(lower "$s")" in active|archived|provisioned|declined|suspended) ;;
              *) invalid_choice "$s" "active|archived|provisioned|declined|suspended" ;; esac
          done
        fi
        states=$(lower "$2"); shift 2 ;;
      owneremail) owneremail=1; shift ;;
      # One courses.aliases.list per class; with formatjson a JSON-aliases column holding the API's items as they come,
      # each an OBJECT: [{"alias": "d:gg-C1"}] (doPrintCourses dumps them raw; only the non-JSON branch reads ['alias']).
      # GamGUI's mock first printed bare strings, and its planner read them as strings (review, 2026-11-11).
      # course_aliases.tsv holds the objects as GAM prints them. GamGUI's handler at 07c505d.
      alias|aliases) aliases=1; shift ;;
      aliasesincolumns) not_modelled "print courses aliasesincolumns" ;;
      # Audit runs (plan F3): `show all countsonly` adds each class's teacher and student counts to its JSON (`teachers`,
      # `students`: _saveParticipants, `course[role] = jcount`) and a JSON-teachers and JSON-students column holding the
      # counts (doPrintCourses, 7.52.04 :52337-52500). A roster Google won't return (notFound, serviceNotAvailable) is passed
      # over by _getCourseAliasesMembers and counted 0, without a word: GAM_MOCK_STATE/roster_gone/<course id>. GamGUI's
      # handler at db579c7.
      show) need_value $# "show"; case "$(lower "$2")" in none|all|students|teachers) show=$(lower "$2") ;;
        *) invalid_choice "$2" "none|all|students|teachers" ;; esac; shift 2 ;;
      countsonly) counts=1; shift ;;
      fields)
        need_value $# "CourseFieldNameList"; [ -n "$2" ] || empty_arg "CourseFieldNameList"
        for f in $(printf '%s' "$2" | tr ',' ' '); do
          case "$(lower "$f")" in
            aliases|alternatelink|calendarid|coursegroupemail|coursematerialsets|coursestate|creationtime|description|descriptionheading|heading|enrollmentcode|gradebooksettings|guardiansenabled|id|levels|name|owneremail|ownerid|ownername|room|section|subject|students|teacherfolder|teachergroupemail|teachers|updatetime) ;;
            *) invalid_choice "$f" "CourseFieldName" ;;
          esac
        done
        shift 2 ;;
      formatjson) fj=1; shift ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ "$fj" = 1 ] || not_modelled "print courses without formatjson"
  [ -z "$ids" ] || [ -z "$teacher$student$states" ] || not_modelled "print courses by ID and by a filter at once"
  classroom_token
  # A person Classroom doesn't know: entityUnknownWarning → "<Teacher|Student>: <x>, Does not exist", and no table. Classroom
  # knows a domain account, and anyone it lists in a class.
  [ -z "$teacher" ] || classroom_knows "$teacher" || does_not_exist "Teacher" "$teacher"
  [ -z "$student" ] || classroom_knows "$student" || does_not_exist "Student" "$student"
  missing=""
  for id in $ids; do
    case "$id" in *[!0-9]*) missing="$missing $id"; continue ;; esac
    grep -qF "\"id\": \"$id\"" "$GAM_MOCK_FIXTURES/courses.json" || missing="$missing $id"
  done
  for id in $missing; do printf 'Course: %s, Does not exist\n' "$id" 1>&2; done
  { [ "$show" = none ] && [ "$counts" = 0 ]; } || { [ "$show" = all ] && [ "$counts" = 1 ] && [ "$aliases" = 0 ]; } \
    || not_modelled "print courses with show other than all countsonly (or with aliases)"
  if [ "$aliases" = 1 ]; then printf 'id,JSON,JSON-aliases\n'
  elif [ "$counts" = 1 ]; then printf 'id,JSON,JSON-teachers,JSON-students\n'
  else printf 'id,JSON\n'; fi
  while IFS= read -r record || [ -n "$record" ]; do
    [ -n "$record" ] || continue
    id=$(json_text id "$record")
    if [ -n "$ids" ]; then case " $ids " in *" $id "*) ;; *) continue ;; esac; fi
    [ -z "$teacher" ] || course_has "$id" teachers "$teacher" || continue
    [ -z "$student" ] || course_has "$id" students "$student" || continue
    if [ -n "$states" ] && [ "$states" != all ]; then
      state=$(lower "$(json_text courseState "$record")")
      case ",$states," in *",$state,"*) ;; *) continue ;; esac
    fi
    [ "$owneremail" = 1 ] || record=$(printf '%s' "$record" | sed 's/"ownerEmail": "[^"]*", //')
    # An owner GAM can't look up (_convertCourseUserIdToEmailName: deleted, or out of reach), marked by
    # $GAM_MOCK_STATE/ownergone/<owner id>: the class is still printed, its ownerEmail "Unknown user", and the first time each
    # owner comes up GAM warns (entityDoesNotHaveItemWarning, with its count) and the read ends ENTITY_DOES_NOT_EXIST_RC (56).
    owner=$(json_text ownerId "$record")
    course_n=$((${course_n:-0} + 1))
    if [ "$owneremail" = 1 ] && [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/ownergone/$owner" ]; then
      record=$(printf '%s' "$record" | sed 's/"ownerEmail": "[^"]*"/"ownerEmail": "Unknown user"/')
      case " ${gone:-} " in *" $owner "*) ;; *)
        printf 'Course: %s, Owner ID: %s, Does not exist (%s/%s)\n' "$id" "$owner" "$course_n" "$(grep -c . "$GAM_MOCK_FIXTURES/courses.json")" 1>&2
        gone="${gone:-} $owner" ;;
      esac
    fi
    if [ "$aliases" = 1 ]; then
      gam_row "$id" "$record" "$(grep "^$id$(printf '\t')" "$GAM_MOCK_FIXTURES/course_aliases.tsv" | cut -f 2)"
    elif [ "$counts" = 1 ]; then
      n_t=0; n_s=0
      if [ -z "${GAM_MOCK_STATE:-}" ] || [ ! -e "$GAM_MOCK_STATE/roster_gone/$id" ]; then
        n_t=$(course_participants_row "$id" | cut -f 3 | grep -o '"emailAddress"' | wc -l | tr -d ' ')
        n_s=$(course_participants_row "$id" | cut -f 4 | grep -o '"emailAddress"' | wc -l | tr -d ' ')
      fi
      # The JSON's keys sorted, as GAM prints it: `students` and `teachers` sort after every field the record holds.
      gam_row "$id" "${record%\}}, \"students\": $n_s, \"teachers\": $n_t}" "$n_t" "$n_s"
    else
      gam_row "$id" "$record"
    fi
  done < "$GAM_MOCK_FIXTURES/courses.json"
  [ -z "$missing" ] || exit 56
  [ -z "${gone:-}" ] || exit 56
  exit 0
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "course-participants" ]; then
  shift 2
  ids=""; show=all; fj=0; states=""
  while [ $# -gt 0 ]; do
    case "$1" in
      course|class) need_value $# "CourseEntity"; [ -n "$2" ] || empty_arg "CourseEntity"; ids="$ids $2"; shift 2 ;;
      teacher|student) not_modelled "print course-participants by $1" ;;
      states)   # every class in these states, one row each (<CourseStateList>: `all` only on its own)
        need_value $# "CourseStateList"; [ -n "$2" ] || empty_arg "CourseStateList"
        if [ "$(lower "$2")" != all ]; then
          for s in $(printf '%s' "$2" | tr ',' ' '); do
            case "$(lower "$s")" in active|archived|provisioned|declined|suspended) ;;
              *) invalid_choice "$s" "active|archived|provisioned|declined|suspended" ;; esac
          done
        fi
        states=$(lower "$2"); shift 2 ;;
      show)
        need_value $# "all|students|teachers"
        case "$2" in all|students|teachers) show=$2 ;; *) invalid_choice "$2" "all|students|teachers" ;; esac
        shift 2 ;;
      formatjson) fj=1; shift ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ "$fj" = 1 ] || not_modelled "print course-participants without formatjson"
  [ -z "$ids" ] || [ -z "$states" ] || not_modelled "print course-participants by ID and by states at once"
  [ -n "$ids$states" ] || not_modelled "print course-participants of every class in every state"
  classroom_token
  if [ -n "$states" ]; then     # the classes in those states, in courses.json's order
    while IFS= read -r record || [ -n "$record" ]; do
      [ -n "$record" ] || continue
      state=$(lower "$(json_text courseState "$record")")
      [ "$states" = all ] || case ",$states," in *",$state,"*) ;; *) continue ;; esac
      ids="$ids $(json_text id "$record")"
    done < "$GAM_MOCK_FIXTURES/courses.json"
  fi
  missing=""
  for id in $ids; do
    case "$id" in *[!0-9]*) missing="$missing $id"; continue ;; esac
    [ -n "$(course_participants_row "$id")" ] || missing="$missing $id"
  done
  for id in $missing; do printf 'Course: %s, Does not exist\n' "$id" 1>&2; done
  case "$show" in
    all) printf 'courseId,courseName,JSON-teachers,JSON-students\n' ;;
    teachers) printf 'courseId,courseName,JSON-teachers\n' ;;
    students) printf 'courseId,courseName,JSON-students\n' ;;
  esac
  for id in $ids; do
    row=$(course_participants_row "$id"); [ -n "$row" ] || continue
    name=$(printf '%s' "$row" | cut -f 2); teachers=$(printf '%s' "$row" | cut -f 3); students=$(printf '%s' "$row" | cut -f 4)
    case "$show" in
      all) gam_row "$id" "$name" "$teachers" "$students" ;;
      teachers) gam_row "$id" "$name" "$teachers" ;;
      students) gam_row "$id" "$name" "$students" ;;
    esac
  done
  [ -z "$missing" ] || exit 56
  exit 0
fi
# Ported from GamGUI's mock (#182).
# A group's settings (roadmap 4.4), from group_settings.tsv (made up; one row a group, setting and Google's value), or as an
# `update group` under GAM_MOCK_STATE left them. A group is one the file lists; GAM reads and writes no settings of an
# abuse@ or postmaster@ group (GroupIsAbuseOrPostmaster at the 7.52.04 tag), and its update still says Updated.
settings_file() {
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/group_settings.tsv" ]; then echo "$GAM_MOCK_STATE/group_settings.tsv"
  else echo "$GAM_MOCK_FIXTURES/group_settings.tsv"; fi
}
settings_group() { awk -F '\t' -v g="$1" '$1 == g { f = 1 } END { exit !f }' "$(settings_file)"; }
settings_skipped() { case "$1" in abuse@*|postmaster@*) return 0 ;; esac; return 1; }
gs_value() {  # <attribute> <value>: Google's value as GAM sends it (getChoice drops `_`/`-`, lowercased), or GAM's refusal
  v=$(lower "$2" | tr -d '_-')
  case "$1" in
    allowexternalmembers|allowwebposting|isarchived)
      case "$v" in true|on|yes|enabled|1) echo true ;; false|off|no|disabled|0) echo false ;;
        *) not_modelled "a group setting's <Boolean> left out" ;; esac ;;
    whocanpostmessage) case "$v" in
      nonecanpost|allmanagerscanpost|allmemberscanpost|allownerscanpost|allindomaincanpost|anyonecanpost) ;;
      *) invalid_choice "$2" "nonecanpost|allmanagerscanpost|allmemberscanpost|allownerscanpost|allindomaincanpost|anyonecanpost" ;; esac ;;
    whocanjoin) case "$v" in anyonecanjoin|allindomaincanjoin|invitedcanjoin|canrequesttojoin) ;;
      *) invalid_choice "$2" "anyonecanjoin|allindomaincanjoin|invitedcanjoin|canrequesttojoin" ;; esac ;;
    whocanviewmembership) case "$v" in allindomaincanview|allmemberscanview|allmanagerscanview|allownerscanview) ;;
      *) invalid_choice "$2" "allindomaincanview|allmemberscanview|allmanagerscanview|allownerscanview" ;; esac ;;
    messagemoderationlevel) case "$v" in moderateallmessages|moderatenonmembers|moderatenewmembers|moderatenone) ;;
      *) invalid_choice "$2" "moderateallmessages|moderatenonmembers|moderatenewmembers|moderatenone" ;; esac ;;
  esac
  case "$1" in allowexternalmembers|allowwebposting|isarchived) return ;; esac
  # Google's name, as GAM's choice map gives it whichever spelling it was handed
  case "$v" in
    nonecanpost) echo NONE_CAN_POST ;;
    allmanagerscanpost) echo ALL_MANAGERS_CAN_POST ;;
    allmemberscanpost) echo ALL_MEMBERS_CAN_POST ;;
    allownerscanpost) echo ALL_OWNERS_CAN_POST ;;
    allindomaincanpost) echo ALL_IN_DOMAIN_CAN_POST ;;
    anyonecanpost) echo ANYONE_CAN_POST ;;
    anyonecanjoin) echo ANYONE_CAN_JOIN ;;
    allindomaincanjoin) echo ALL_IN_DOMAIN_CAN_JOIN ;;
    invitedcanjoin) echo INVITED_CAN_JOIN ;;
    canrequesttojoin) echo CAN_REQUEST_TO_JOIN ;;
    allindomaincanview) echo ALL_IN_DOMAIN_CAN_VIEW ;;
    allmemberscanview) echo ALL_MEMBERS_CAN_VIEW ;;
    allmanagerscanview) echo ALL_MANAGERS_CAN_VIEW ;;
    allownerscanview) echo ALL_OWNERS_CAN_VIEW ;;
    moderateallmessages) echo MODERATE_ALL_MESSAGES ;;
    moderatenonmembers) echo MODERATE_NON_MEMBERS ;;
    moderatenewmembers) echo MODERATE_NEW_MEMBERS ;;
    moderatenone) echo MODERATE_NONE ;;
  esac
}
gs_field() {  # <attribute>: the Groups Settings API's name
  case "$1" in
    allowexternalmembers) echo allowExternalMembers ;; allowwebposting) echo allowWebPosting ;; isarchived) echo isArchived ;;
    whocanpostmessage) echo whoCanPostMessage ;; whocanjoin) echo whoCanJoin ;; whocanviewmembership) echo whoCanViewMembership ;;
    messagemoderationlevel) echo messageModerationLevel ;;
  esac
}

# `gam info group <group> quick fields <the app's list> formatjson` -> one JSON line, keys sorted, the settings merged into the
# group's own fields (infoGroups). A group the file doesn't list fails as GAM's per-group failure does (exit 50, no line).
if [ "${1:-}" = "info" ] && { [ "${2:-}" = "group" ] || [ "${2:-}" = "groups" ]; }; then
  [ -n "${3:-}" ] || missing_arg "GroupEntity"
  group=$(lower "$3")
  [ $# -eq 7 ] && [ "$4" = quick ] && [ "$5" = fields ] && [ "$7" = formatjson ] || not_modelled "info group $*"
  [ "$6" = "email,whocanpostmessage,whocanjoin,whocanviewmembership,allowexternalmembers,messagemoderationlevel,allowwebposting,isarchived" ] \
    || not_modelled "info group fields $6"
  if settings_skipped "$group"; then printf '{"email": "%s"}\n' "$group"; exit 0; fi
  settings_group "$group" || { printf 'Group: %s, Show Failed: Does not exist\n' "$group" 1>&2; exit 50; }
  { awk -F '\t' -v g="$group" '$1 == g { print $2 "\t" $3 }' "$(settings_file)"; printf 'email\t%s\n' "$group"; } | LC_ALL=C sort \
    | awk -F '\t' 'BEGIN { printf "{" } { printf "%s\"%s\": \"%s\"", (NR > 1 ? ", " : ""), $1, $2 } END { print "}" }'
  exit 0
fi

# `gam update group <group> <setting> <value>...` -> each of the seven settings the app offers, checked as GAM checks it; any
# other attribute isn't modelled. GAM sends them in one settings update: Google keeps the rest. locked@example.com is a group
# whose update Google refuses (the wording is made up: Google's own reaches the screen as it comes).
if [ "${1:-}" = "update" ] && { [ "${2:-}" = "group" ] || [ "${2:-}" = "groups" ]; } && \
   case "${4:-}" in whocanpostmessage|whocanjoin|whocanviewmembership|allowexternalmembers|messagemoderationlevel|allowwebposting|isarchived) true ;; *) false ;; esac; then
  group=$(lower "$3"); shift 3; changes=""
  while [ $# -gt 0 ]; do
    case "$1" in
      whocanpostmessage|whocanjoin|whocanviewmembership|allowexternalmembers|messagemoderationlevel|allowwebposting|isarchived) ;;
      *) not_modelled "update group attribute $1" ;;
    esac
    [ $# -ge 2 ] || missing_arg "value for $1"
    value=$(gs_value "$1" "$2") || exit $?
    changes="$changes$(gs_field "$1")	$value
"
    shift 2
  done
  if settings_skipped "$group"; then echo "Group: $group, Updated"; exit 0; fi   # GAM's word, though it wrote nothing
  settings_group "$group" || { printf 'Group: %s, Update Failed: Does not exist\n' "$group" 1>&2; exit 50; }
  if [ "$group" = "locked@example.com" ]; then
    printf 'Group: %s, Update Failed: Invalid Value\n' "$group" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    [ -e "$GAM_MOCK_STATE/group_settings.tsv" ] || cp "$GAM_MOCK_FIXTURES/group_settings.tsv" "$GAM_MOCK_STATE/group_settings.tsv"
    printf '%s' "$changes" | awk -F '\t' -v g="$group" 'NR == FNR { if ($1 != "") v[$1] = $2; next }
      $1 == g && ($2 in v) { print g "\t" $2 "\t" v[$2]; next } { print }' - "$GAM_MOCK_STATE/group_settings.tsv" \
      > "$GAM_MOCK_STATE/group_settings.tmp"
    mv "$GAM_MOCK_STATE/group_settings.tmp" "$GAM_MOCK_STATE/group_settings.tsv"
  fi
  echo "Group: $group, Updated"
  exit 0
fi
# `gam info user <addr>` -> THAT user's record, keyed on the address like GAM. An address that isn't in
# the directory fails the way GAM does — returning Alice for anyone was the same lie as the
# group-members bug in the failure log.
# Like the Directory API, an address matches case-insensitively and an ALIAS resolves to the account
# that owns it (Alice's a.anders@) — the record's primaryEmail then differs from what was asked.
if [ "${1:-}" = "info" ] && [ "${2:-}" = "user" ]; then
  [ -n "${3:-}" ] || missing_arg "UserItem"
  addr=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]')
  # INFOREFUSED: Google refuses the read (a missing scope or a rate limit), not "does not exist":
  # GAM's entityActionFailedWarning, ACTION_FAILED_RC, as signout_refused below.
  case "$3" in *INFOREFUSED*) printf 'User: %s, Show Failed: Not Authorized to access this resource/api\n' "$3" 1>&2; exit 50 ;; esac
  # An account suspended since the directory was read (the Admin console, another admin): with GAM_MOCK_STATE,
  # $GAM_MOCK_STATE/suspended/<user> makes its record say so.
  record=$(user_record "$addr") || true
  [ -n "$record" ] || no_such_user "$3"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/suspended/$addr" ]; then
    record=$(printf '%s' "$record" | sed 's/"suspended": false/"suspended": true/')
  fi
  # Phones changed since the directory was read (the Admin console, the person): with GAM_MOCK_STATE,
  # $GAM_MOCK_STATE/phones/<user> (a JSON list) is the record's phones. No fixture record has any.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/phones/$addr" ]; then
    record="{\"phones\": $(tr -d '\n' < "$GAM_MOCK_STATE/phones/$addr"), ${record#\{}"
  fi
  # Close Out's check asks for `archived` (roadmap 4.5): the Directory API answers it for every account, false unless one is
  # archived ($GAM_MOCK_STATE/archived/<user>, set by a test: the mock's `update user … archived on` keeps no state, as its
  # suspend keeps none). No fixture record has it.
  case " $* " in *archived*)
    case "$record" in *'"archived":'*) ;; *)
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/archived/$addr" ]; then flag=true; else flag=false; fi
      record="{\"archived\": $flag, ${record#\{}" ;;
    esac ;;
  esac
  printf '%s\n' "$record"
  exit 0
fi
# `gam print group-members group <addr> formatjson` -> GAM's CSV, a `group` and a `JSON` column per member
# (gam/__init__.py:37588-37595), and the header alone for a memberless group. The JSON holds the group too,
# and each default member field (GROUPMEMBERS_DEFAULT_FIELDS, :37424), empty where a member has none
# (:37640-37648, :37741-37750). Only that shape, the one the app sends: without formatjson GAM flattens each
# member into columns this mock doesn't model. The address matches a group's whole address,
# case-insensitively, as the Directory API's groupKey does: a substring once answered for `xsales@` and
# refused `SALES@`. Anything else, a user's address included, isn't a group: code that has to tell a person
# from a group would otherwise pass here and break live. GAM's groupNotFound/domainNotFound/forbidden ->
# entityUnknownWarning (getGroupMembers, gam/__init__.py:37647-37649 at 7.52.01; :2578): in the domain (example.com) or
# google.com "Group: <addr>, Does not exist", ENTITY_DOES_NOT_EXIST_RC 56; any other domain (a personal or partner
# address) entityServiceNotApplicableWarning, "Group: <addr>, Service not applicable/Does not exist" (glmsgs.py:508),
# SERVICE_NOT_APPLICABLE_RC 73.
# `gam print group-members` bare (a named report run on Reports, plan F7a; GamGUI #178): every group's members, the titles
# GROUPMEMBERS_DEFAULT_FIELDS group,type,role,id,status,email even with no row (doPrintGroupMembers at 7.52.04); a group with
# no member has no row. GAM_MOCK_STATE/members_gone/<group> is a group whose member list Google refused (groupNotFound,
# forbidden, serviceNotAvailable…): entityUnknownWarning "Group: <g>, Does not exist (i/N)", the group skipped, the others
# kept, exit 56 (getGroupMembers). Members of type EXTERNAL aren't modelled.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "group-members" ] && [ $# -eq 2 ]; then
  echo "group,type,role,id,status,email"
  gm_rc=0; gm_i=0; gm_n=$(grep -c . "$GAM_MOCK_FIXTURES/groups.json")
  while IFS= read -r grp || [ -n "$grp" ]; do
    [ -n "$grp" ] || continue
    gm_i=$((gm_i + 1)); gm_addr=$(json_text email "$grp")
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/members_gone/$gm_addr" ]; then
      printf 'Group: %s, Does not exist (%s/%s)\n' "$gm_addr" "$gm_i" "$gm_n" 1>&2; gm_rc=56; continue
    fi
    members_of "$gm_addr" | while IFS= read -r m; do
      [ -n "$m" ] || continue
      gam_row "$gm_addr" "$(json_opt type "$m")" "$(json_opt role "$m")" "$(json_opt id "$m")" "$(json_opt status "$m")" \
        "$(json_opt email "$m")"
    done
  done < "$GAM_MOCK_FIXTURES/groups.json"
  exit "$gm_rc"
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "group-members" ]; then
  [ $# -ge 3 ] || { echo "ERROR: mock: print group-members without a group isn't modelled" 1>&2; exit 2; }
  [ "$3" = "group" ] || invalid_arg "$3"
  [ $# -ge 4 ] || missing_arg "GroupItem"
  [ -n "$4" ] || empty_arg "GroupItem"
  [ $# -ge 5 ] || { echo "ERROR: mock: print group-members without formatjson isn't modelled" 1>&2; exit 2; }
  [ "$5" = "formatjson" ] || invalid_arg "$5"
  [ $# -eq 5 ] || invalid_arg "$6"
  addr=$(printf '%s' "$4" | tr '[:upper:]' '[:lower:]')
  if ! is_group "$addr"; then
    case "$addr" in
      *@example.com|*@google.com) does_not_exist "Group" "$4" ;;
      *) printf 'Group: %s, Service not applicable/Does not exist\n' "$4" 1>&2; exit 73 ;;
    esac
  fi
  echo "group,JSON"
  members_of "$addr" | while IFS= read -r member; do
    gam_row "$addr" "$member"
  done
  exit 0
fi

# `gam user <email> show vacation` (no formatjson) -> parseable text, like real GAM. With GAM_MOCK_STATE
# and a stored setting for the user, the stored one in GAM's _showVacation shape (a date, else
# Started/NotSpecified while it is on); otherwise canned.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "show" ] && [ "${4:-}" = "vacation" ]; then
  [ $# -eq 4 ] || invalid_arg "$5"
  need_user "$2" Show
  if is_quiet "$2"; then exit 0; fi
  # Gmail off for this user (a GAM_MOCK_STATE/nogmail/<user> marker): GAM's per-user service refusal, in
  # the wording GamGUI's error fixture records ("<Service> Service/App not enabled"), exit 1.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$2" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$2" 1>&2; exit 1
  fi
  vdir="${GAM_MOCK_STATE:-}/vacation/$2"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -d "$vdir" ]; then
    stored() { if [ -f "$vdir/$1" ]; then cat "$vdir/$1"; else printf '%s' "$2"; fi; }
    on="$(stored enabled False)"
    printf 'User: %s, Vacation:\n  Enabled: %s\n  Contacts Only: %s\n  Domain Only: %s\n' \
      "$2" "$on" "$(stored contactsonly False)" "$(stored domainonly False)"
    if [ -f "$vdir/start" ]; then printf '  Start Date: %s\n' "$(cat "$vdir/start")"
    elif [ "$on" = True ]; then echo "  Start Date: Started"; fi
    if [ -f "$vdir/end" ]; then printf '  End Date: %s\n' "$(cat "$vdir/end")"
    elif [ "$on" = True ]; then echo "  End Date: NotSpecified"; fi
    printf '  Subject: %s\n  Message:\n' "$(stored subject None)"
    stored message None | sed 's/^/    /'; echo
    exit 0
  fi
  case "$2" in   # each fixture user's own setting
    alice@example.com) on=True; subject="Out of office"; message="I am away until next week." ;;
    carol@example.com) on=False; subject="Conference week"; message="Carol is at a conference." ;;
    *) on=False; subject=None; message=None ;;
  esac
  printf 'User: %s, Vacation:\n  Enabled: %s\n  Contacts Only: False\n  Domain Only: False\n' "$2" "$on"
  printf '  Subject: %s\n  Message:\n    %s\n' "$subject" "$message"
  exit 0
fi

# `gam report users ...` -> usage CSV on stdout. GAM's progress goes to stderr (doReport, gam/__init__.py
# :14505 and :14558; show_gettings on by default): "Getting Reports for all users", then the page count, written
# after a CR and ended with CR LF while show_gettings_got_nl is off (:5260-5271, :5620-5623). A report Google
# refuses (a GAM_MOCK_STATE/noreports marker): accessErrorExit after the progress line (:14595-14596), here as
# when the admin can't read the customer either (:669-701), INVALID_DOMAIN_RC.
# Only GamGUI's shape (GAMCommands.report_users): `date <Date> parameters <service:parameter,...>`, read before
# the progress line as doReport reads them (:14363-14381): a field without ":" is GAM's invalid argument, a service
# outside USER_REPORT_SERVICES (:13582-13590) its invalid choice. Another shape GAM takes isn't modelled. The date's
# words are need_date's, approximate. A known lie: the CSV holds all four parameters whatever was asked for (GAM
# prints only those asked for); kept, so the output the fixtures recorded stays the same.
if [ "${1:-}" = "report" ] && [ "${2:-}" = "users" ]; then
  [ "${3:-}" = "date" ] && [ "${5:-}" = "parameters" ] && [ $# -le 6 ] || not_modelled "report users without GamGUI's date and parameters"
  need_date "$4"
  [ $# -eq 6 ] || missing_arg "String"
  printf '%s\n' "$6" | tr ', ' '\n\n' | while IFS= read -r field; do
    [ -n "$field" ] || continue
    case "$field" in
      *:*) case "${field%%:*}" in
             accounts|chat|classroom|docs|drive|gmail|gplus) ;;
             *) invalid_choice "${field%%:*}" "accounts|chat|classroom|docs|drive|gmail|gplus" ;;
           esac ;;
      *) usage_error "Invalid argument: Expected <service:parameter>" ;;
    esac
  done || exit $?
  printf 'Getting Reports for all users\n' 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/noreports" ]; then
    printf '\nERROR: Customer ID: my_customer, Domain: example.com, User: admin@example.com, Access Forbidden\n' 1>&2
    exit 61
  fi
  printf '\rGot 3 Reports for all users on 2026-06-16...\r\n' 1>&2
  cat <<'EOF'
email,date,accounts:used_quota_in_mb,drive:num_items_created,gmail:num_emails_received,gmail:num_emails_sent
alice@example.com,2026-06-16,608873,1,125,10
bob@example.com,2026-06-16,1048576,0,5,0
carol@example.com,2026-06-16,2048,2,40,3
EOF
  exit 0
fi

# `gam report <application> (user <u>|all)|(select users <list>) start -<N>h|-<N>d end now [ip <IP>] [events <names>]
# maxactivities <N>` (doReport's activity form, GAM 7.48.30 :14084-14960), for the applications the app reads: "Getting all
# Activities for <u>" (or "all users"), then a CSV row per event, newest first (SortRows on id.time), from
# report_<application>.csv: the accounts' rows, or all; `ip` keeps that address's (actorIpAddress); `events` those names;
# `maxactivities` the newest N per account; an account listed twice is read once (GAM's entity list drops repeats). No
# fixture is the titles alone ("name"): no events. An account that isn't a user is the API's badRequest,
# entityUnknownWarning: "User: <u>, Does not exist", exit 56, after the others' rows; outside the domain (example.com)
# it is "Service not applicable/Does not exist", exit 73. The admin log's accounts are the actor only with `userisactor` (without it GAM
# filters USER_EMAIL==<u>, the events affecting them, read as `user all`, :14779-14788: the API sees no account to refuse,
# so one that isn't a user reads none). Gmail over 30 days is the API's bad request (doReport's own
# comment: no more than 30 days apart): exit 56 for a named account, "ERROR: Bad Request" exit 53 for all. With
# GAM_MOCK_STATE/nolog/<application>, the edition doesn't keep that log: systemErrorExit(GOOGLE_API_ERROR_RC), exit 4
# (Google's words approximate). A known lie: every fixture event is answered whatever the window (the dates are fixed).
# Google's own account warnings in the sign-in log (suspicious_login, account_disabled_*) have no actor: the account is
# `affected_email_address` (as Google's logs show). A named account's read is matched on the actor, so it
# leaves them out, the strict guess: whether Google's per-account read returns them is for the live check.
# The start is only the app's forms: `-<N>h` or `-<N>d` with `end now`, or (a read further back) a start and an end as
# `yyyy-mm-ddThh:mm:ssZ`. An end as a time keeps the events before it (`id.time`), the end's own second left out: the
# strict guess, as whether Google's endTime includes it isn't documented (the app reads a second past and drops repeats).
# Gmail's 30 days count between the two times. The start still keeps every event (the lie above). Only the app's shape.
# Chrome (:14790-14797): doReport reads userKey all and maps a named user to the filter DEVICE_USER==<u>, the computer's
# own login name ("carol"), so a work address finds none of a Mac's events, though a Chromebook's (its account) it does;
# nothing checks the address, so a non-user isn't refused, and the value is compared exactly as Google may. Its
# event names are capitals (REPORT_ACTIVITIES_UPPERCASE_EVENTS). The app reads an account both ways: GAM's own `user
# <address>`, and `user all filter PROFILE_USER_NAME==<address>`, the account signed in to the profile, the one filter
# modelled, for Chrome with `user all`; a Chrome `select` isn't modelled. An event without an IP address column is never
# one `ip` keeps. Every Gmail event is `delivery`: what happened is `event_info.mail_event_type` (Google's appendix "Gmail
# Activity Events"; GAM's `gmaileventtypes` reads it there, :14854-14862), kept nested as `parameters.N…` beside
# `message_info` (:14865-14899: a messageValue parameter isn't purged). The fixture has a view by the attacker's address
# (31) beside the sends (1): real logs hold every message the attacker read (2026-10-23). Which of the two parameters
# comes first is a guess; the reader names each by its chain, not its place. Receipts (2) carry their sender one level
# deeper, `message_info.source` (`address`, `from_header_address`): doReport keeps a messageValue parameter whole
# (purge_parameters False, GAM 7.48.34 :14865-14899) and flattenJSON writes it `parameters.1.messageValue.parameter.3.
# messageValue.parameter.N…`; the names inside `source` are Google's Gmail log schema's, not yet seen live (L3o). The vendor's
# email (inv-4471, billing@vendor.example) reached carol@ at 13:41 on 10-19, before Chrome saw her type her password, and
# alice@ too; beside it an outside newsletter in the 72 hours before, a colleague's email (inside), and an outside email from
# four days before: the incoming phish's candidates and what isn't one.
if [ "${1:-}" = "report" ] && case "${2:-}" in login|logins|token|tokens|oauthtoken|gmail|accessevaluation|chat|useraccounts|drive|doc|docs|takeout|admin|mobile|devices|chrome|saml|calendar|calendars|groups|group|rules|contextawareaccess|vault|\
geminiinworkspaceapps|gemini|geminiforworkspace|meet|hangoutsmeet|contacts|keep|tasks|admindataaction|accesstransparency|access|datastudio|lookerstudio|\
groupsenterprise|enterprisegroups|profile|ldap|directorysync|gcp|cloud|cloudsearch|classroom|datamigration|meethardware|assignments|graduation) true ;;
  *) false ;; esac; then
  case "$2" in logins) app=login ;; tokens|oauthtoken) app=token ;; doc|docs) app=drive ;; devices) app=mobile ;; calendars) app=calendar ;;
    group) app=groups ;; gemini|geminiforworkspace) app=geminiinworkspaceapps ;; hangoutsmeet) app=meet ;; access) app=accesstransparency ;;
    lookerstudio) app=datastudio ;; enterprisegroups) app=groupsenterprise ;; cloud) app=gcp ;; *) app=$2 ;; esac
  shift 2; who=""; start=""; end=""; ip=""; max=""; events=""; actor=""; filter=""; selected=""
  while [ $# -gt 0 ]; do
    case "$1" in
      user) need_value $# "EmailAddress"; who=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]'); shift 2 ;;
      select) [ "${2:-}" = users ] || not_modelled "report select ${2:-}"; need_value $(($# - 1)) "UserList"
              who=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]'); selected=1; shift 3 ;;
      filter|filters) need_value $# "String"; filter="$2"; shift 2 ;;
      start|starttime) need_value $# "Time"; start="$2"; shift 2 ;;
      end|endtime) need_value $# "Time"; end="$2"; shift 2 ;;
      ip) need_value $# "String"; ip="$2"; shift 2 ;;
      maxactivities) need_value $# "Number"; max="$2"; shift 2 ;;
      event|events) need_value $# "EventNameList"; events=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]'); shift 2 ;;
      userisactor) actor=1; shift ;;
      *) not_modelled "report $app with $1" ;;
    esac
  done
  [ -n "$who" ] && [ -n "$start" ] && [ -n "$max" ] || not_modelled "report $app without user, start and maxactivities"
  iso='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
  case "$end" in ""|now|NOW) before="" ;; *) printf '%s' "$end" | grep -Eq "$iso" || not_modelled "report end $end"; before=$end ;; esac
  case "$start" in
    -*)
      span=${start#-}; unit=${span#"${span%?}"}; count=${span%?}
      case "$unit:$count" in [hHdD]:[0-9]*) case "$count" in *[!0-9]*) usage_error "Invalid argument: Expected <(+|-)<Number>(m|h|d|w|y)>" ;; esac ;;
        *) usage_error "Invalid argument: Expected <(+|-)<Number>(m|h|d|w|y)>" ;; esac
      case "$unit" in [dD]) hours=$((count * 24)) ;; *) hours=$count ;; esac
      [ -z "$before" ] || not_modelled "report start $start with end $before" ;;
    *)
      # A window as two times, both or neither (the app's, fixed once and read page by page): the hours between them. A
      # time that isn't one (a 13th month, Feb 30) is GAM's parse error; macOS's date rolls those over, so it must read
      # back the same. An end before the start is GAM's usage error (StartEndTime); an end equal to it isn't modelled.
      printf '%s' "$start" | grep -Eq "$iso" && [ -n "$before" ] || not_modelled "report start $start"
      for t in "$start" "$before"; do
        [ "$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$t" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" = "$t" ] \
          || usage_error "Invalid argument: Expected <$(printf '%s' "$t" | tr '[:lower:]' '[:upper:]')>: not a valid date/time"
      done
      from=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$start" +%s); to=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$before" +%s)
      [ "$to" -ge "$from" ] || usage_error "Invalid argument: Expected <end time after start time>"
      [ "$to" -gt "$from" ] || not_modelled "report end $before equal to start $start"
      hours=$(( (to - from + 3599) / 3600 )) ;;
  esac
  [ -z "$actor" ] || [ "$app" = admin ] || not_modelled "report $app userisactor"
  match=""
  # doReport's REPORT_ACTIVITIES_UPPERCASE_EVENTS: these logs' event names are capitals; the rest, lower case.
  case "$app" in admin|chrome|contextawareaccess|mobile|takeout|accesstransparency|cloudsearch|datamigration|datastudio|directorysync|\
    gcp|meethardware|profile) events=$(printf '%s' "$events" | tr '[:lower:]' '[:upper:]') ;; esac
  if [ "$app" = chrome ]; then
    [ -z "$selected" ] || not_modelled "report chrome select users"
    if [ -n "$filter" ]; then
      [ "$who" = all ] || not_modelled "report chrome user $who with a filter"
      case "$filter" in PROFILE_USER_NAME==?*) ;; *) not_modelled "report chrome filter $filter" ;; esac
      by=PROFILE_USER_NAME; match=${filter#PROFILE_USER_NAME==}   # as given: GAM passes a filter unchanged
    elif [ "$who" != all ]; then
      by=DEVICE_USER; match=$who; who=all
    fi
  else
    [ -z "$filter" ] || not_modelled "report $app filter"
  fi
  case "$max" in ""|*[!0-9]*) usage_error "Invalid argument: Expected <Number>" ;; esac
  case "$who" in *[[:space:]]*) not_modelled "an account list like $who" ;; esac
  if [ "$who" = all ]; then printf 'Getting all Activities for all users\n' 1>&2; fi
  if [ "$app" = gmail ] && [ "$hours" -gt 720 ]; then
    if [ "$who" = all ]; then printf '\nERROR: Bad Request\n' 1>&2; exit 53; fi
    printf 'name\n'
    for account in $(printf '%s' "$who" | tr ',' ' '); do printf 'User: %s, Does not exist\n' "$account" 1>&2; done
    exit 56
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nolog/$app" ]; then
    printf "\nERROR: 400: This application's log isn't available for this customer - invalid\n" 1>&2; exit 4
  fi
  file="$GAM_MOCK_FIXTURES/report_$app.csv"
  if [ -f "$file" ]; then head -n 1 "$file"; else printf 'name\n'; fi
  missing=""; rc=56; seen=" "
  # The admin log without userisactor reads the events that affected the account (USER_EMAIL), not what it did.
  filtered=""
  if [ "$app" = admin ] && [ -z "$actor" ]; then by=USER_EMAIL; filtered=1; elif [ -z "$match" ]; then by=actor.email; fi
  for account in $(printf '%s' "$who" | tr ',' ' '); do
    case "$seen" in *" $account "*) continue ;; esac
    seen="$seen$account "
    if [ "$account" != all ]; then
      printf 'Getting all Activities for %s\n' "$account" 1>&2
      if [ -z "$filtered" ] && ! in_directory "$account"; then
        case "$account" in
          *@example.com) printf 'User: %s, Does not exist\n' "$account" 1>&2; rc=56 ;;   # setSysExitRC: the last one wins
          *) printf 'User: %s, Service not applicable/Does not exist\n' "$account" 1>&2; rc=73 ;;
        esac
        missing=1; continue
      fi
    fi
    [ -f "$file" ] || continue
    tail -n +2 "$file" | awk -F, -v who="$account" -v ip="$ip" -v events="$events" -v by="$by" -v only="$match" \
      -v before="$before" -v header="$(head -n 1 "$file")" '
      BEGIN { n = split(header, h, ","); for (i = 1; i <= n; i++) col[h[i]] = i
              m = split(events, e, ","); for (i = 1; i <= m; i++) want[e[i]] = 1 }
      (only != "" ? ((by in col) && $col[by] == only) : (who == "all" || ((by in col) && $col[by] == who))) \
        && (ip == "" || (("ipAddress" in col) && $col["ipAddress"] == ip)) && (m == 0 || ($1 in want)) \
        && (before == "" || (("id.time" in col) && $col["id.time"] < before))' \
      | head -n "$max"
  done
  [ -z "$missing" ] || exit "$rc"
  exit 0
fi

# Ported from GamGUI's mock (#193).
# GAM's loops over standard input (roadmap 5.4's signature fast path): `csv - … gam user ~User signature ~signature html`
# and `file - print signature`. mock_gam_loops.py does GAM's looping and runs this mock once per row or person, so the
# strict one-person handlers below answer each; any other `csv` or `file -` shape is refused there.
if [ "${1:-}" = "csv" ] || [ "${1:-}" = "config" ] || { [ "${1:-}" = "file" ] && [ "${2:-}" = "-" ]; }; then
  exec python3 "$(dirname "$0")/mock_gam_loops.py" "$0" "$@"
fi

# `gam user <email> show signature` (no formatjson) -> THAT address's signature, as text. Without
# `primary` or `default`, printShowSignature gets the one send-as named by the address given, not the
# list (gam/__init__.py:78862-78865), and _showSendAs prints it (78560-78591): `SendAs Address: <addr>`
# (with the display name before it when one is set), its fields indented, `Signature:`, then the body
# (`None` when empty) as Ind.MultiLineText prints it (gamlib/glindent.py:45-46): every "\n" followed by
# the indent, then rstrip, so only "\n" starts an indented line. Only that shape: the app sends no option.
# With GAM_MOCK_STATE and a signature the mock set, that one, in the form GAM stored it; otherwise each
# fixture user's own. (rstrip here strips ASCII whitespace only; Python's also strips Unicode spaces,
# which every reader strips again.)
if [ "${1:-}" = "user" ] && [ "${3:-}" = "show" ] && [ "${4:-}" = "signature" ]; then
  [ $# -eq 4 ] || invalid_arg "$5"
  known_user "$2" || not_a_user "$2" Show
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$2" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$2" 1>&2; exit 1
  fi
  sfile="${GAM_MOCK_STATE:-}/signature/$2"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$sfile" ]; then
    sig=$(cat "$sfile"; printf .); sig=${sig%.}
  else
    case "$2" in
      alice@example.com) sig='Best,<br>Alice' ;;
      carol@example.com) sig='Carol Clark<br>Operations' ;;
      *) sig='' ;;
    esac
  fi
  [ -n "$sig" ] || sig=None
  shown=$(printf '%s\n' "$sig" | LC_ALL=C sed '1!s/^/    /'; printf .); shown=${shown%.}
  while :; do case "$shown" in *[[:space:]]) shown=${shown%?} ;; *) break ;; esac; done
  printf 'SendAs Address: <%s>\n  IsPrimary: True\n  Default: True\n  Signature:\n    %s\n' "$2" "$shown"
  exit 0
fi

# `gam print groups member <email>` -> CSV of THAT user's group emails: the groups listing them directly, in
# GAM's order (alice: sales, staff; bob: staff; carol: it; dana: none, the header alone). For an address
# that isn't a user the Directory API says "Invalid Input: memberKey" and GAM stops (invalidMember ->
# entityActionFailedExit, ACTION_FAILED_RC; read from the vendored build — wording approximate).
if [ "${1:-}" = "print" ] && [ "${2:-}" = "groups" ] && [ "${3:-}" = "member" ]; then
  [ -n "${4:-}" ] || missing_arg "EmailItem"
  [ $# -eq 4 ] || invalid_arg "$5"
  user=$(printf '%s' "$4" | tr '[:upper:]' '[:lower:]')
  known_user "$user" || { echo "ERROR: Group:, Print Failed: Invalid Input: memberKey" 1>&2; exit 50; }
  echo "email"
  while IFS= read -r record; do
    group=$(json_text email "$record")
    if member_record "$group" "$user" | grep -qF '"type": "USER"'; then echo "$group"; fi
  done < "$GAM_MOCK_FIXTURES/groups.json"
  exit 0
fi

# The org unit tree: the fixture users' units and two more (GamGUI's at 82290f0). GAM_MOCK_STATE/no_org_units is a tenant
# with none below the root.
org_units() {
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/no_org_units" ]; then return 0; fi
  printf '/Sales\n/Sales/West\n/Staff\n/Students\n'
}
# `gam print orgs|ous` bare (a named report run on Reports, plan F7a; GamGUI #178): doPrintOrgs' default titles
# orgUnitPath,orgUnitId,name,parentOrgUnitId, every unit below the root, the root never a row (type all, no showparent); with
# no unit below the root `_getOrgUnits` gives [] and GAM still writes the titles, exit 0. GAM_MOCK_STATE/orgs_failed is
# orgunits.list failing with backendError: "Organizational Unit: /, Failed: Does not exist", exit 50, and no CSV at all
# (doPrintOrgs returns); GAM_MOCK_STATE/org_units_refused the API refused, exit 12.
if [ "${1:-}" = "print" ] && { [ "${2:-}" = "orgs" ] || [ "${2:-}" = "ous" ]; } && [ $# -eq 2 ]; then
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/org_units_refused" ]; then
    printf "\nERROR: Not Authorized to access this resource/api\n" 1>&2; exit 12
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/orgs_failed" ]; then
    printf 'Organizational Unit: /, Failed: Does not exist\n' 1>&2; exit 50
  fi
  echo "orgUnitPath,orgUnitId,name,parentOrgUnitId"
  n=0
  for path in $(org_units); do
    n=$((n + 1)); parent=${path%/*}
    gam_row "$path" "id:03ph8a2z$n" "${path##*/}" "id:03ph8a2z$( [ -n "$parent" ] && org_units | grep -nxF -- "$parent" | cut -d: -f1 || echo 0)"
  done
  exit 0
fi
# Ported from GamGUI's mock (#169): the org-unit tree read, a move, and the Builder's create, rename and delete.
is_org_unit() { [ "$1" = "/" ] || org_units | grep -qxF -- "$1"; }
# `gam print orgs fields <OrgUnitFieldNameList>` (doPrintOrgs, read from the vendored build): plain CSV, no formatjson, the
# root never a row. With no unit below the root `_getOrgUnits` gives [] and GAM still writes the titles; when the read
# fails it gives None and GAM writes nothing (the error and its code come first).
if [ "${1:-}" = "print" ] && { [ "${2:-}" = "orgs" ] || [ "${2:-}" = "ous" ]; }; then
  [ "${3:-}" = "fields" ] && [ $# -eq 4 ] || not_modelled "print orgs without exactly one fields list"
  [ "$(lower "$4")" = "orgunitpath,name,description" ] || not_modelled "print orgs fields $4"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/org_units_refused" ]; then
    printf "\nERROR: Not Authorized to access this resource/api\n" 1>&2; exit 12
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/org_units_notice" ]; then echo "A notice GAM printed"; fi
  echo "orgUnitPath,name,description"
  if [ -z "${GAM_MOCK_STATE:-}" ] || [ ! -e "$GAM_MOCK_STATE/no_org_units" ]; then
    for path in $(org_units); do gam_row "$path" "${path##*/}" ""; done
  fi
  exit 0
fi

org_path() {  # getOrgUnitItem: `root` is the top-level unit, anything else is made absolute
  case "$1" in root) printf '/' ;; /*) printf '%s' "$1" ;; *) printf '/%s' "$1" ;; esac
}
has_units_below() { org_units | awk -v p="$1/" 'index($0, p) == 1 { f = 1 } END { exit !f }'; }
moved_into() {  # <path>: a user the mock's move put there (GAM_MOCK_STATE/moved/<user> holds the unit)
  [ -n "${GAM_MOCK_STATE:-}" ] && [ -d "$GAM_MOCK_STATE/moved" ] && grep -rqxF -- "$1" "$GAM_MOCK_STATE/moved"
}
org_failed() {  # <path> <action> <reason>: entityActionFailedWarning, ACTION_FAILED_RC. Wording approximate.
  printf 'Organizational Unit: %s, %s Failed: %s\n' "$1" "$2" "$3" 1>&2
  exit 50
}
# `gam update org <OrgUnitItem> name <String>` (_doUpdateOrgs): the name is a getString, never empty; Google refuses a unit
# it can't find, a name with a `/` (invalidOrgunitName), and a name a sibling already has. The root has no name to change.
if [ "${1:-}" = "update" ] && { [ "${2:-}" = "org" ] || [ "${2:-}" = "ou" ]; } && [ "${4:-}" = "name" ]; then
  [ -n "${3:-}" ] || missing_arg "OrgUnitItem"
  [ $# -eq 5 ] || not_modelled "update org with more than a name"
  [ -n "$5" ] || empty_arg "String"
  ou=$(org_path "$3")
  [ "$ou" != "/" ] || org_failed "$ou" "Update" "Invalid Org Unit"
  is_org_unit "$ou" || org_failed "$ou" "Update" "Does not exist"
  case "$5" in */*) org_failed "$ou" "Update" "Invalid Org Unit Name: $5" ;; esac
  parent=${ou%/*}
  ! is_org_unit "$parent/$5" || org_failed "$ou" "Update" "Invalid Org Unit: $parent/$5 already exists"
  echo "Organizational Unit: $ou, Updated"
  exit 0
fi
# `gam create org <OrgUnitPath> [description <String>]` (doCreateOrg): the parent is the path's own and must exist (no
# `buildpath`); Google refuses a path that is already a unit, which GAM reports as a duplicate (entityDuplicateWarning,
# ENTITY_DUPLICATE_RC).
if { [ "${1:-}" = "create" ] || [ "${1:-}" = "add" ]; } && { [ "${2:-}" = "org" ] || [ "${2:-}" = "ou" ]; }; then
  [ -n "${3:-}" ] || missing_arg "OrgUnitPath"
  [ $# -eq 3 ] || { [ $# -eq 5 ] && [ "$4" = "description" ]; } || not_modelled "create org with more than a description"
  ou=$(org_path "$3"); parent=${ou%/*}; [ -n "$parent" ] || parent="/"
  is_org_unit "$parent" || org_failed "$ou" "Create" "Parent Organizational Unit: $parent, Does not exist"
  if is_org_unit "$ou"; then printf 'Organizational Unit: %s, Duplicate\n' "$ou" 1>&2; exit 57; fi
  echo "Organizational Unit: $ou, Created"
  exit 0
fi
# `gam delete org <OrgUnitItem>` (_doDeleteOrgs): Google refuses (conditionNotMet) a unit that still holds people or units,
# and one it can't find. The fixture users sit in /Staff and /Students, /Sales holds /Sales/West, and a user the mock moved
# sits where it moved them. Devices aren't modelled.
if [ "${1:-}" = "delete" ] && { [ "${2:-}" = "org" ] || [ "${2:-}" = "ou" ]; }; then
  [ -n "${3:-}" ] || missing_arg "OrgUnitItem"
  [ $# -eq 3 ] || usage_error "Unknown argument: $4"
  ou=$(org_path "$3")
  { [ "$ou" != "/" ] && is_org_unit "$ou"; } || org_failed "$ou" "Delete" "Does not exist"
  if has_units_below "$ou" || moved_into "$ou" || grep -qF "\"orgUnitPath\": \"$ou\"" "$GAM_MOCK_FIXTURES/print_users.json"; then
    org_failed "$ou" "Delete" "Cannot delete an organizational unit that has users or child organizational units"
  fi
  echo "Organizational Unit: $ou, Deleted"
  exit 0
fi
# `gam update org <OrgUnitItem> move user <email>` (doUpdateOrgs): GAM resolves the unit first and refuses one it can't
# find before moving anyone; then the user, who must exist. Wording approximate.
if [ "${1:-}" = "update" ] && { [ "${2:-}" = "org" ] || [ "${2:-}" = "ou" ]; }; then
  [ -n "${3:-}" ] || missing_arg "OrgUnitItem"
  { [ "${4:-}" = "move" ] || [ "${4:-}" = "add" ]; } && [ "${5:-}" = "user" ] && [ $# -eq 6 ] \
    || not_modelled "update org other than move user <email> or name <String>"
  is_org_unit "$3" || does_not_exist_exit "Organizational Unit" "$3"
  known_user "$(lower "$6")" || does_not_exist "User" "$6"
  if [ -n "${GAM_MOCK_STATE:-}" ]; then mkdir -p "$GAM_MOCK_STATE/moved"; printf '%s\n' "$3" > "$GAM_MOCK_STATE/moved/$(lower "$6")"; fi
  echo "User: $6, Organizational Unit: $3, Moved"
  exit 0
fi

# `gam print domains formatjson` -> GAM's CSV, a `domainName` and a `JSON` column per domain (gam/__init__.py
# :17097, :17127): the Directory API's Domains resource, its domain aliases nested in it. The tenant
# (mock_gam/domains.json): example.com (primary, aliased by alias.example.net) and a secondary example.net.
# GAM also takes todrive and showitemcountonly, without formatjson flattens the record into columns this
# mock doesn't model, and quotechar changes the CSV itself; the app sends none of them, so each is refused
# rather than answered in a guessed shape.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "domains" ]; then
  shift 2; fj=""
  while [ $# -gt 0 ]; do
    case "$1" in
      formatjson) fj=1; shift ;;
      quotechar) [ -n "$fj" ] || invalid_arg "$1"; [ -n "${2:-}" ] || missing_arg "Character"
        not_modelled "print domains with quotechar" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print domains without formatjson"
  print_formatjson domainName domains.json
  exit 0
fi

# `gam print groups [fields <GroupFieldNameList>]* formatjson` -> GAM's CSV, an `email` and a `JSON` column
# per group (gam/__init__.py:36720-36724, header :36870, :37014), the record holding the fields asked for
# (and the address, which GAM always prints). Each field must be a <GroupFieldName> (grammar 3975), matched
# as GAM matches it, lowercased with underscores dropped; another is GAM's invalid choice. Only the four the
# app asks for, together, are modelled (mock_gam/groups.json holds them); fewer would need the records cut
# down. The count is a string, as the Directory API sends an int64 (approximate). GAM also takes quotechar,
# and without formatjson flattens the record into columns; the app sends neither, so each is refused rather
# than answered in a guessed shape.
GROUP_FIELDS="admincreated|aliases|allowexternalmembers|allowgooglecommunication|allowwebposting|archiveonly|customfootertext|customreplyto|customrolesenabledforsettingstobemerged|defaultmessagedenynotificationtext|description|directmemberscount|email|enablecollaborativeinbox|collaborative|favoriterepliesontop|id|includecustomfooter|includeinglobaladdresslist|gal|isarchived|maxmessagebytes|memberscanpostasthegroup|messagedisplayfont|messagemoderationlevel|name|primarylanguage|replyto|sendmessagedenynotification|showingroupdirectory|spammoderationlevel|whocanaddreferences|whocanadd|whocanaddexternalmembers|whocanapprovemessages|whocanassigntopics|whocanassistcontent|whocancontactowner|whocandeleteanypost|whocandeletetopics|whocandiscovergroup|whocanenterfreeformtags|whocanhideabuse|whocaninvite|whocanjoin|whocanleavegroup|whocanlocktopics|whocanmaketopicssticky|whocanmarkduplicate|whocanmarkfavoritereplyonanytopic|whocanmarkfavoritereplyonowntopic|whocanmarknoresponseneeded|whocanmoderatecontent|whocanmodifytagsandcategories|whocanmovetopicsin|whocanmovetopicsout|whocanpostannouncements|whocanpostmessage|whocantaketopics|whocanunassigntopic|whocanunmarkfavoritereplyonanytopic|whocanviewgroup|whocanviewmembership"
if [ "${1:-}" = "print" ] && [ "${2:-}" = "groups" ]; then
  shift 2; fj=""; want=" email "
  while [ $# -gt 0 ]; do
    case "$1" in
      fields)
        need_value $# "GroupFieldNameList"
        [ -n "$2" ] || empty_arg "GroupFieldNameList"
        set -f   # a field of `*` is a word, not a glob
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          field=$(printf '%s' "$field" | tr '[:upper:]' '[:lower:]' | tr -d '_')
          case "|$GROUP_FIELDS|" in *"|$field|"*) ;; *) invalid_choice "$field" "$GROUP_FIELDS" ;; esac
          case "$field" in
            email|name|description|directmemberscount) want="$want$field " ;;
            *) not_modelled "print groups field $field" ;;
          esac
        done
        set +f
        shift 2 ;;
      formatjson) fj=1; shift ;;
      quotechar)
        [ -n "$fj" ] || invalid_arg "$1"
        need_value $# "Character"
        not_modelled "print groups with quotechar" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print groups without formatjson"
  for field in name description directmemberscount; do
    case "$want" in *" $field "*) ;; *) not_modelled "print groups without field $field" ;; esac
  done
  # print_formatjson's output, each count as the group's members now are once a write changed them.
  echo "email,JSON"
  while IFS= read -r record; do
    group=$(json_text email "$record")
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/groups/$group" ]; then
      count=$(members_of "$group" | wc -l | tr -d ' ')
      record=$(printf '%s' "$record" | sed "s/\"directMembersCount\": \"[0-9]*\"/\"directMembersCount\": \"$count\"/")
    fi
    gam_row "$group" "$record"
  done < "$GAM_MOCK_FIXTURES/groups.json"
  exit 0
fi

# `<user> print messages query in:drafts max_to_print <n> headers subject showlabels showdate`: the compromised-
# account check's listing of drafts, GamCommands.listMessages, strict,
# as GAM 7.48.30's printShowMessagesThreads runs it, from mock_gam/messages.csv (the DRAFT label) and each
# message's mock_gam/message_headers/<id>. As GAM does: a token for the user (token_refused); showlabels reads the labels
# first, so Gmail off is userGmailServiceNotEnabledWarning (73); "Getting all Messages…" on stderr; Spam and Trash aren't
# listed without includespamtrash, so a message in $GAM_MOCK_STATE/trashed/<id> is left out; none is NO_ENTITIES_FOUND_RC
# (60) with the header line alone; at most max_to_print (0 is no limit, as GAM's maxToProcess). The Subject under its
# SMTP_HEADERS_MAP name; Date is Gmail's own time (showdate). Column order approximate; the app reads by name. Only that one
# label term and that one header.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "messages" ] && [ "${5:-}" = "query" ] \
   && [ "${7:-}" = "max_to_print" ] && [ "${9:-}" = "headers" ] && [ "${10:-}" = "subject" ]; then
  user=$2; query=$6; max=$8
  [ "$#" -eq 12 ] && [ "${11}" = showlabels ] && [ "${12}" = showdate ] || not_modelled "a listing other than the check's"
  case "$query" in in:drafts) want=DRAFT ;; *) not_modelled "a listing of $query" ;; esac
  case "$max" in ''|*[!0-9]*) usage_error "Invalid argument: Expected <integer x>=0>" ;; esac
  columns="User threadId id Subject Date LabelsCount Labels"
  if ! known_user "$user"; then gam_row $columns; token_refused "$user" Print; fi
  if is_quiet "$user"; then gam_row $columns; exit 0; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; gam_row $columns; exit 73
  fi
  printf 'Getting all Messages that match query ((%s)) for %s\n' "$query" "$user" 1>&2
  gam_row $columns
  n=0
  while IFS=, read -r owner id message tags; do
    [ "$owner" = "$user" ] || continue
    case " $tags " in *" $want "*) ;; *) continue ;; esac
    if [ -n "${GAM_MOCK_STATE:-}" ] && { [ -e "$GAM_MOCK_STATE/trashed/$id" ] || [ -e "$GAM_MOCK_STATE/deleted/$id" ]; }; then continue; fi
    [ "$max" -eq 0 ] || [ "$n" -lt "$max" ] || break
    data="$GAM_MOCK_FIXTURES/message_headers/$id"
    [ -f "$data" ] || not_modelled "message $id's headers"
    field() { sed -n "s/^$1: //p" "$data" | head -n 1; }
    set -- $tags
    gam_row "$user" "$(field Gmail-ThreadId)" "$id" "$(field Subject)" "$(field Gmail-InternalDate)" "$#" "$tags"
    n=$((n + 1))
  done < "$GAM_MOCK_FIXTURES/messages.csv"
  if [ "$n" -eq 0 ]; then printf '\rGot 0 Messages that matched query ((%s)) for %s...\r\n' "$query" "$user" 1>&2; exit 60; fi
  exit 0
fi

# `<user> delete messages ids <MessageIDEntity>` (8195-8199; _processMessagesThreads with ids: no doit, no count check):
# the compromised-account step that deletes the chosen drafts for good. As GAM 7.48.30 does: a token for the user;
# getProfile, so Gmail off is userGmailServiceNotEnabledWarning (73); "User: <u>, Delete N Messages"; then Gmail's
# batchDelete, message_batch_size (50) at a time: each "  User: <u>, Message: <id>, Deleted (j/N)", or a batch holding an ID
# the mailbox doesn't have (messages.csv, not already deleted) failing whole, "  User: <u>, Message: <the first five>,...,
# Delete Failed: Invalid message id(s) (a-b/N)" on stderr (entityActionFailedWarning, exit 50), the other batches done.
# Gmail's word for a valid-looking but missing ID is approximate. With GAM_MOCK_STATE a deleted message is
# $GAM_MOCK_STATE/deleted/<id>. $GAM_MOCK_STATE/unavailable/<user>: Gmail's serviceNotAvailable, which _batchDeleteModifyMessages
# passes over without a word (mcount += bcount), every batch skipped, exit 0. Only a list of ASCII letters, digits, `-`, `_` and
# commas is modelled: GAM splits on whitespace too, and reads a file for a list selector.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "delete" ] && [ "${4:-}" = "messages" ] && [ "${5:-}" = "ids" ]; then
  user=$2
  [ $# -ge 6 ] || missing_arg "MessageIDEntity"
  [ $# -eq 6 ] || invalid_arg "$7"
  case "$6" in *[!A-Za-z0-9_,-]*) not_modelled "a message ID list like $6" ;; esac
  if is_quiet "$user"; then exit 0; fi
  case "$(printf '%s' "$6" | tr '[:upper:]' '[:lower:]' | tr -d '_-')" in csvkmd|csvsubkey|csv|csvfile|file|csvdata) not_modelled "delete messages ids from $6" ;; esac
  known_user "$user" || token_refused "$user" Delete
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 73
  fi
  set -f; ids=$(printf '%s' "$6" | tr ',' ' '); set +f
  n=$(printf '%s\n' $ids | grep -c . || true); failed=""
  if [ "$n" -eq 0 ]; then printf 'User: %s, Messages: 0, Not Deleted: No Messages matched\n' "$user" 1>&2; exit 60; fi
  if [ "$n" -eq 1 ]; then noun=Message; else noun=Messages; fi
  printf 'User: %s, Delete %s %s\n' "$user" "$n" "$noun"
  have() { grep -q "^$user,$1," "$GAM_MOCK_FIXTURES/messages.csv" && ! { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/deleted/$1" ]; }; }
  done_count=0
  set -- $ids
  while [ $# -gt 0 ]; do
    batch=""; k=0
    while [ $# -gt 0 ] && [ "$k" -lt 50 ]; do batch="$batch $1"; k=$((k + 1)); shift; done
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/unavailable/$user" ]; then done_count=$((done_count + k)); continue; fi
    bad=""
    for id in $batch; do have "$id" || bad=1; done
    if [ -n "$bad" ]; then
      shown=$(printf '%s\n' $batch | head -n 5 | paste -sd, -); [ "$k" -gt 5 ] && shown="$shown,..."
      printf '  User: %s, Message: %s, Delete Failed: Invalid message id(s) (%s-%s/%s)\n' "$user" "$shown" "$((done_count + 1))" \
        "$((done_count + k))" "$n" 1>&2
      failed=1; done_count=$((done_count + k)); continue
    fi
    for id in $batch; do
      done_count=$((done_count + 1)); of=""; [ "$n" -gt 1 ] && of=" ($done_count/$n)"
      if [ -n "${GAM_MOCK_STATE:-}" ]; then mkdir -p "$GAM_MOCK_STATE/deleted"; : > "$GAM_MOCK_STATE/deleted/$id"; fi
      printf '  User: %s, Message: %s, Deleted%s\n' "$user" "$id" "$of"
    done
  done
  [ -z "$failed" ] || exit 50
  exit 0
fi

# `<user> print messages query rfc822msgid:<id> includespamtrash max_to_print <n> headers all showlabels showdate`: the
# Phishing screen's recipients read (GamCommands.searchMessages, detail .headers), strict, as GAM 7.48.30's
# printShowMessagesThreads runs it, from the mailboxes in mock_gam/messages.csv and each message's headers in
# mock_gam/message_headers/<id> (its `Gmail-` lines are Gmail's own fields; the rest its headers, in order; made up).
# With GAM_MOCK_STATE, $GAM_MOCK_STATE/trashed/<id> is in Trash (still found: includespamtrash), deleted/<id> purged
# (gone), and nogmail/<user> Gmail off. As GAM does:
#   - a token for the user (token_refused, "User Print Failed"); with showlabels the labels are read first, so Gmail off is
#     userGmailServiceNotEnabledWarning (73) before any list;
#   - the list ("Getting all Messages…" on stderr), at most max_to_print (0 is no limit); none sets NO_ENTITIES_FOUND_RC (60);
#   - the CSV (_printMessage, SortTitles): User,threadId,id, GAM's default headers, LabelsCount,Labels, then every other
#     header name sorted; each header under its own name, a repeat as "<name> 1"; Date is the message's own time
#     (showdate overwrites the header); the header line is printed even with no row, after any failure.
# The same read answers Users' "Search a mailbox" (MailboxSearch, docs/domains/compromised-account.md slice 3): a query of
# space-separated Gmail terms, each modelled from the fixtures: `rfc822msgid:<id>`; `in:<label>` (the message's labels,
# case aside: the compromised-account check's `in:scheduled` is the SCHEDULED label, carol@'s one scheduled phish, a name
# for the live check to confirm); `from:<text>` (its From header) and `to:<text>` (To, Cc or Bcc), case aside, as part of the header;
# `newer_than:<N>d|h`, a known lie: every fixture message is newer (their dates are fixed). Any other term, or a message
# whose headers the fixtures don't hold, is refused as not modelled, never answered more kindly than Gmail.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "messages" ] && [ "${5:-}" = "query" ]; then
  user=$2; query=$6
  shift 6
  spamtrash=""; all=""; labels=""; dates=""; most=0
  while [ $# -gt 0 ]; do
    word=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '_')
    case "$word" in
      includespamtrash) spamtrash=1; shift ;;
      maxtoprint)
        [ $# -ge 2 ] || missing_arg "integer x>=0"
        case "$2" in ''|*[!0-9]*) usage_error "Invalid argument: Expected <integer x>=0>" ;; esac
        most=$2; shift 2 ;;
      headers)
        [ $# -ge 2 ] || missing_arg "String"
        [ "$2" = all ] || not_modelled "print messages with headers other than all"
        all=1; shift 2 ;;
      showlabels) labels=1; shift ;;
      showdate) dates=1; shift ;;
      *) not_modelled "an rfc822msgid: search with $1" ;;
    esac
  done
  { [ -n "$spamtrash" ] && [ -n "$all" ] && [ -n "$labels" ] && [ -n "$dates" ]; } \
    || not_modelled "an rfc822msgid: search other than the recipients read"
  [ -n "$query" ] || empty_arg "Query"
  if is_quiet "$user"; then echo "User,threadId,id,Date,LabelsCount,Labels"; exit 0; fi
  set -f
  for term in $query; do
    case "$term" in
      *[*?[]*) not_modelled "a Gmail term like $term" ;;
      rfc822msgid:?*|in:?*|from:?*|to:?*) ;;
      newer_than:[0-9]*[dh]) case "${term#newer_than:}" in *[!0-9dh]*|*[dh]?*) not_modelled "a Gmail term like $term" ;; esac ;;
      *) not_modelled "a Gmail term like $term" ;;
    esac
  done
  set +f
  # Each term of the query, against one message: its Message-ID, its labels, and its header file (`Gmail-` lines aside).
  matches() {  # <message-id> <labels> <id>; the terms hold no glob character (refused above)
    for term in $query; do
      case "$term" in
        rfc822msgid:*) [ "$1" = "${term#rfc822msgid:}" ] || return 1 ;;
        in:*) want=$(printf '%s' "${term#in:}" | tr '[:lower:]' '[:upper:]')
              case " $2 " in *" $want "*) ;; *) return 1 ;; esac ;;
        newer_than:*) ;;
        from:*|to:*)
          [ -f "$GAM_MOCK_FIXTURES/message_headers/$3" ] || not_modelled "message $3's headers"
          case "$term" in from:*) names='^From:' ;; *) names='^(To|Cc|CC|Bcc|BCC):' ;; esac
          grep -E "$names" "$GAM_MOCK_FIXTURES/message_headers/$3" | grep -qiF -- "${term#*:}" || return 1 ;;
      esac
    done
    return 0
  }
  base="User
threadId
id
Date
Subject
From
Reply-To
To
Delivered-To
Content-Type
Message-ID
LabelsCount
Labels"
  header_only() { gam_row $(printf '%s' "$base" | tr '\n' ' '); }
  if ! known_user "$user"; then header_only; token_refused "$user" Print; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2
    header_only; exit 73
  fi
  printf 'Getting all Messages that match query ((%s)) for %s\n' "$query" "$user" 1>&2
  ids=""; labels_of=""
  while IFS=, read -r owner id message tags; do
    [ "$owner" = "$user" ] || continue
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/trashed/$id" ]; then now="$tags TRASH"; else now=$tags; fi
    matches "$message" "$now" "$id" || continue
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/deleted/$id" ]; then continue; fi
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/trashed/$id" ]; then tags="$tags TRASH"; fi
    ids="$ids $id"
    labels_of="$labels_of
$id $tags"
    # At most max_to_print (GAM's maxToProcess; 0 is no limit).
    set -- $ids
    if [ "$most" -gt 0 ] && [ "$#" -ge "$most" ]; then break; fi
  done < "$GAM_MOCK_FIXTURES/messages.csv"
  if [ -z "$ids" ]; then
    printf '\rGot 0 Messages that matched query ((%s)) for %s...\r\n' "$query" "$user" 1>&2
    header_only; exit 60
  fi
  rows=$(mktemp -d)
  trap 'rm -rf "$rows"' EXIT
  n=0
  for id in $ids; do
    n=$((n + 1)); data="$GAM_MOCK_FIXTURES/message_headers/$id"
    [ -f "$data" ] || not_modelled "message $id's headers"
    tags=$(printf '%s\n' "$labels_of" | sed -n "s/^$id //p")
    {
      printf 'User\t%s\nthreadId\t%s\nid\t%s\n' "$user" "$(sed -n 's/^Gmail-ThreadId: //p' "$data")" "$id"
      # Each header under its own name, a repeat numbered from 1 (headerCounts); Date is replaced below.
      awk '/^Gmail-/ { next } { name = substr($0, 1, index($0, ": ") - 1); value = substr($0, index($0, ": ") + 2)
             c = seen[name]++; if (c > 0) name = name " " c; if (name != "Date") print name "\t" value }' "$data"
      printf 'Date\t%s\n' "$(sed -n 's/^Gmail-InternalDate: //p' "$data")"
      set -- $tags
      printf 'LabelsCount\t%s\nLabels\t%s\n' "$#" "$tags"
    } > "$rows/$n"
  done
  extras=$(cut -f1 "$rows"/* | LC_ALL=C sort -u | while IFS= read -r name; do
    printf '%s\n' "$base" | grep -qxF -- "$name" || printf '%s\n' "$name"; done)
  columns="$base
$extras"
  printf '\rGot %s Messages that matched query ((%s)) for %s...\r\n' "$n" "$query" "$user" 1>&2
  # The header, then each message's cells in the same order.
  old_ifs=$IFS; IFS='
'
  set --
  for column in $columns; do [ -n "$column" ] && set -- "$@" "$column"; done
  IFS=$old_ifs
  gam_row "$@"
  i=0
  while [ "$i" -lt "$n" ]; do
    i=$((i + 1))
    old_ifs=$IFS; IFS='
'
    set --
    for column in $columns; do
      [ -n "$column" ] || continue
      set -- "$@" "$(awk -F '\t' -v k="$column" '$1 == k { print substr($0, length($1) + 2); exit }' "$rows/$i")"
    done
    IFS=$old_ifs
    gam_row "$@"
  done
  exit 0
fi

# `all users print messages query "rfc822msgid:<id> in:spam" includespamtrash headers message-id showlabels`: the Phishing
# screen's read of the copies Gmail filed to Spam (GamCommands.findSpamCopies, SpamCopies), strict, as GAM 7.48.30's
# printShowMessagesThreads runs it over every active user (isSuspended=False, by address), from mock_gam/messages.csv and
# each message's mock_gam/message_headers/<id>. With GAM_MOCK_STATE, nogmail/<user> is Gmail off, deleted/<id> gone and
# trashed/<id> in Trash with its SPAM label kept beside TRASH (whether Gmail's messages.trash drops SPAM isn't known here,
# so the app has to skip a copy in Trash by that label either way). Labels are the fixture's system labels, never a user
# label whose name holds a space (GAM joins names with one; the reader's own tests carry that case). As GAM does:
#   - every argument read first (getArgument: lowercased, `_` dropped), `query` needing a value; only this one form;
#   - the users listed ("Got <n> Users..."), then each in order, numbered (i/n) past one: showlabels reads the labels
#     first, so Gmail off is userGmailServiceNotEnabledWarning (73) before that user's "Getting all Messages…" line; the
#     list, Spam and Trash included (includeSpamTrash), of that Message-ID in Spam; none sets NO_ENTITIES_FOUND_RC (60);
#   - the CSV once every user is read (CSVPrintFile): User,threadId,id, the Message-ID header under its SMTP_HEADERS_MAP
#     name, LabelsCount,Labels; the header line even with no row; the last code set stands (setSysExitRC).
if [ "${1:-}" = "all" ] && [ "${2:-}" = "users" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "messages" ]; then
  shift 4
  query=""; queries=0; spamtrash=""; header=""; labels=""
  while [ $# -gt 0 ]; do
    word=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '_')
    case "$word" in
      query)
        [ $# -ge 2 ] || missing_arg "Query"
        [ -n "$2" ] || empty_arg "Query"
        queries=$((queries + 1)); query=$2; shift 2 ;;
      includespamtrash) spamtrash=1; shift ;;
      headers)
        [ $# -ge 2 ] || missing_arg "String"
        [ "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')" = message-id ] || not_modelled "all users print messages with headers $2"
        header=1; shift 2 ;;
      showlabels) labels=1; shift ;;
      *) not_modelled "all users print messages with $1" ;;
    esac
  done
  { [ "$queries" -eq 1 ] && [ -n "$spamtrash" ] && [ -n "$header" ] && [ -n "$labels" ]; } \
    || not_modelled "all users print messages other than the read of copies in Spam"
  case "$query" in
    "rfc822msgid:"*" in:spam") msgid=${query#rfc822msgid:}; msgid=${msgid% in:spam} ;;
    *) not_modelled "a Gmail query other than rfc822msgid:<id> in:spam" ;;
  esac
  case "$msgid" in ''|*[[:space:]]*) not_modelled "a Gmail query other than rfc822msgid:<id> in:spam" ;; esac
  users=$(grep -vF '"suspended": true' "$GAM_MOCK_FIXTURES/print_users.json" \
    | sed -n 's/.*"primaryEmail": "\([^"]*\)".*/\1/p' | LC_ALL=C sort)
  count=$(printf '%s\n' "$users" | grep -c . || true)
  printf 'Getting all Users that match query (isSuspended=False isGuest=False), may take some time on a large Google Workspace Account...\n' 1>&2
  printf 'Got %s Users...\r\n' "$count" 1>&2
  rows=""; rc=0; i=0
  for user in $users; do
    i=$((i + 1))
    if [ "$count" -gt 1 ]; then n=" ($i/$count)"; else n=""; fi
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
      printf 'User: %s, Gmail Service/App not enabled%s\n' "$user" "$n" 1>&2
      rc=73; continue
    fi
    printf 'Getting all Messages that match query ((%s)) for %s%s\n' "$query" "$user" "$n" 1>&2
    found=0
    while IFS=, read -r owner id message tags; do
      { [ "$owner" = "$user" ] && [ "$message" = "$msgid" ]; } || continue
      case " $tags " in *" SPAM "*) ;; *) continue ;; esac
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/deleted/$id" ]; then continue; fi
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/trashed/$id" ]; then tags="$tags TRASH"; fi
      data="$GAM_MOCK_FIXTURES/message_headers/$id"
      [ -f "$data" ] || not_modelled "message $id's headers"
      set -- $tags
      rows="$rows$(gam_row "$user" "$(sed -n 's/^Gmail-ThreadId: //p' "$data")" "$id" \
        "$(sed -n 's/^Message-ID: //p' "$data" | head -n 1)" "$#" "$tags")
"
      found=$((found + 1))
    done < "$GAM_MOCK_FIXTURES/messages.csv"
    if [ "$found" -eq 1 ]; then noun=Message; else noun=Messages; fi
    printf '\rGot %s %s that matched query ((%s)) for %s...\r\n' "$found" "$noun" "$query" "$user" 1>&2
    [ "$found" -gt 0 ] || rc=60
  done
  gam_row User threadId id Message-ID LabelsCount Labels
  printf '%s' "$rows"
  exit "$rc"
fi

# Any other `print messages` (no query, or another detail) is refused: until 2026-10-19 a canned pair of rows answered
# every one, whoever's mailbox and whatever was asked.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "messages" ]; then
  not_modelled "print messages other than a query with headers all, showlabels and showdate"
fi

# `<user> trash messages ids <MessageIDEntity>` (8211-8215; _processMessagesThreads with ids: nothing is listed, so Spam is no
# bar; no doit, no count check): the Phishing screen's trash of one mailbox's copies in Spam, by the IDs SpamCopies read. As
# GAM 7.48.30 does: a token for the user; getProfile, so Gmail off is userGmailServiceNotEnabledWarning (73); "User: <u>,
# Trash N Messages"; then Gmail's messages.trash on each ID, a batch request each: "  User: <u>, Message: <id>, Trashed
# (j/N)", or for an ID the mailbox doesn't have (messages.csv, not deleted) "  User: <u>, Message: <id>, Trash Failed: Does
# not exist (j/N)" on stderr (Gmail's notFound by _GMAIL_ERROR_REASON_TO_MESSAGE_MAP; entityActionFailedWarning, exit 50),
# the rest trashed. A copy already in Trash is trashed again without complaint (messages.trash as idempotent: assumed, not
# seen live). With GAM_MOCK_STATE a trashed message is $GAM_MOCK_STATE/trashed/<id>. Only a list of ASCII letters, digits,
# `-`, `_` and commas is modelled: GAM splits on whitespace too, and reads a file for a list selector. A word after the list
# that GAM takes there (doit, a count, csv…) isn't modelled, any other is GAM's invalid argument; and a suspended user's
# mailbox isn't, as for the trash by query: what GAM says for one is unknown.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "trash" ] && [ "${4:-}" = "messages" ] && [ "${5:-}" = "ids" ]; then
  if is_quiet "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"; then exit 0; fi
  user=$2
  [ $# -ge 6 ] || missing_arg "MessageIDEntity"
  if [ $# -gt 6 ]; then
    case "$(printf '%s' "$7" | tr '[:upper:]' '[:lower:]' | tr -d '_')" in
      doit|quick|notquick|maxtotrash|maxtoprocess|maxmessagesperthread|query|querytime*|matchlabel|or|and|labelids|\
      labelmatchpattern|sendermatchpattern|ids|csv) not_modelled "trash messages ids with $7" ;;
      *) invalid_arg "$7" ;;
    esac
  fi
  case "$6" in *[!A-Za-z0-9_,-]*) not_modelled "a message ID list like $6" ;; esac
  case "$(printf '%s' "$6" | tr '[:upper:]' '[:lower:]' | tr -d '_-')" in csvkmd|csvsubkey|csv|csvfile|file|csvdata) not_modelled "trash messages ids from $6" ;; esac
  known_user "$user" || token_refused "$user" Trash
  ! grep -F "\"primaryEmail\": \"$user\"" "$GAM_MOCK_FIXTURES/print_users.json" | grep -qF '"suspended": true' \
    || not_modelled "trash messages as a suspended user"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 73
  fi
  set -f; ids=$(printf '%s' "$6" | tr ',' ' '); set +f
  n=$(printf '%s\n' $ids | grep -c . || true); failed=""
  if [ "$n" -eq 0 ]; then printf 'User: %s, Messages: 0, Not Trashed: No Messages matched\n' "$user" 1>&2; exit 60; fi
  if [ "$n" -eq 1 ]; then noun=Message; else noun=Messages; fi
  printf 'User: %s, Trash %s %s\n' "$user" "$n" "$noun"
  j=0
  for id in $ids; do
    j=$((j + 1)); of=""; [ "$n" -gt 1 ] && of=" ($j/$n)"
    if grep -q "^$user,$id," "$GAM_MOCK_FIXTURES/messages.csv" \
       && ! { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/deleted/$id" ]; }; then
      if [ -n "${GAM_MOCK_STATE:-}" ]; then mkdir -p "$GAM_MOCK_STATE/trashed"; : > "$GAM_MOCK_STATE/trashed/$id"; fi
      printf '  User: %s, Message: %s, Trashed%s\n' "$user" "$id" "$of"
    else
      printf '  User: %s, Message: %s, Trash Failed: Does not exist%s\n' "$user" "$id" "$of" 1>&2
      failed=1
    fi
  done
  [ -z "$failed" ] || exit 50
  exit 0
fi

# ---- One email out of every mailbox (docs/domains/phishing.md) --------------------------------------------------------
# `<UserTypeEntity> trash messages (query <QueryGmail>)+ [quick|notquick] [doit] [max_to_trash <Number>]` (8211-8215), as
# GAM 7.48.30's _processMessagesThreads runs it, for `all users` (every active user, by address: isSuspended=False) or
# `user <email>`. The mailboxes are mock_gam/messages.csv (`user,id,rfc822msgid,labels`, a message a line, made up); with
# GAM_MOCK_STATE a trashed message is $GAM_MOCK_STATE/trashed/<id>, and $GAM_MOCK_STATE/nogmail/<user> a person with
# Gmail off. Only the query the app sends, `rfc822msgid:<id> -in:sent`, is modelled; any other, and the grammar's other
# options, are refused as not modelled. As GAM does:
#   - every argument is read first, each keyword lowercased with `_` dropped (getArgument): `query` needs a value
#     (getString: missing or empty, Cmd.OB_QUERY), `max_to_trash` an integer x>=0 (getInteger), 0 being no limit; any
#     other word is an invalid argument; no query at all is "Missing argument: Expected <query|matchlabel|ids|labelids>";
#   - then per user: a token (token_refused, "User Trash Failed"); Gmail off, userGmailServiceNotEnabledWarning (73); the list
#     leaves Spam and Trash out (includeSpamTrash is False for trash) and, with `quick` (the default), asks Gmail for at
#     most max_to_trash, so only `notquick` sees more than the cap;
#   - none is "Messages: 0, Not Trashed: No Messages matched" (60); over the cap, "Count N exceeds maximum to Trash M"
#     (51); without doit, 'Use the "doit" argument to perform action' (51), each on stderr with (i/n) past one user;
#   - with doit, "Trash N Messages" and each message's "Trashed" on stdout;
#   - every user sets the exit code and the last one set stands (setSysExitRC): a domain's dry run is never 0;
#   - `all users … doit`, a domain-wide trash the app never sends, is refused as not modelled.
if { { [ "${1:-}" = "all" ] && [ "${2:-}" = "users" ]; } || [ "${1:-}" = "user" ]; } && [ "${3:-}" = "trash" ] \
   && [ "${4:-}" = "messages" ]; then
  if [ "${1:-}" = "user" ] && is_quiet "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"; then exit 0; fi
  entity=$1; target=${2:-}
  shift 4
  query=""; queries=0; quick=1; doit=""; max=1
  while [ $# -gt 0 ]; do
    word=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '_')
    case "$word" in
      query)
        [ $# -ge 2 ] || missing_arg "Query"
        [ -n "$2" ] || empty_arg "Query"
        queries=$((queries + 1)); query=$2; shift 2 ;;
      quick) quick=1; shift ;;
      notquick) quick=""; shift ;;
      doit) doit=1; shift ;;
      maxtotrash|maxtoprocess)
        [ $# -ge 2 ] || missing_arg "integer x>=0"
        value=$(printf '%s' "$2" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        case "$value" in ''|*[!0-9]*) usage_error "Invalid argument: Expected <integer x>=0>" ;; esac
        value=$(printf '%s' "$value" | sed 's/^0*//')
        if [ -z "$value" ]; then max=0; elif [ ${#value} -gt 9 ]; then max=999999999; else max=$value; fi
        shift 2 ;;
      matchlabel|or|and|labelids|ids|labelmatchpattern|sendermatchpattern|maxmessagesperthread|csv|todrive|querytime*)
        not_modelled "trash messages with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ "$queries" -gt 0 ] || missing_arg "query|matchlabel|ids|labelids"
  [ "$queries" -eq 1 ] || not_modelled "trash messages with more than one query"
  case "$query" in
    "rfc822msgid:"*" -in:sent") msgid=${query#rfc822msgid:}; msgid=${msgid% -in:sent} ;;
    *) not_modelled "a Gmail query other than rfc822msgid:<id> -in:sent" ;;
  esac
  case "$msgid" in ''|*[[:space:]]*) not_modelled "a Gmail query other than rfc822msgid:<id> -in:sent" ;; esac
  if [ "$entity" = all ]; then
    [ -z "$doit" ] || not_modelled "all users trash messages with doit (the app trashes one mailbox at a time)"
    users=$(grep -vF '"suspended": true' "$GAM_MOCK_FIXTURES/print_users.json" \
      | sed -n 's/.*"primaryEmail": "\([^"]*\)".*/\1/p' | LC_ALL=C sort)
    count=$(printf '%s\n' "$users" | grep -c . || true)
    printf 'Getting all Users that match query (isSuspended=False isGuest=False), may take some time on a large Google Workspace Account...\n' 1>&2
    # getPageMessage(): "Got <n> Users...", the count the reader checks every user's line against.
    printf 'Got %s Users...\r\n' "$count" 1>&2
  else
    known_user "$target" || token_refused "$target" Trash
    ! grep -F "\"primaryEmail\": \"$target\"" "$GAM_MOCK_FIXTURES/print_users.json" | grep -qF '"suspended": true' \
      || not_modelled "trash messages as a suspended user"
    users=$target; count=1
  fi
  rc=0; i=0
  for user in $users; do
    i=$((i + 1))
    if [ "$count" -gt 1 ]; then n=" ($i/$count)"; else n=""; fi
    # The progress first: GAM prints it before the list call that finds Gmail off.
    printf 'Getting all Messages that match query ((%s)) for %s%s\n' "$query" "$user" "$n" 1>&2
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
      printf 'User: %s, Gmail Service/App not enabled%s\n' "$user" "$n" 1>&2
      rc=73; continue
    fi
    # Theirs, with this Message-ID, in neither Sent (the query), Spam nor Trash, and not trashed here since.
    ids=""; found=0
    while IFS=, read -r owner id message labels; do
      { [ "$owner" = "$user" ] && [ "$message" = "$msgid" ]; } || continue
      case " $labels " in *" SENT "*|*" SPAM "*|*" TRASH "*) continue ;; esac
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/trashed/$id" ]; then continue; fi
      if [ -n "$quick" ] && [ "$max" -gt 0 ] && [ "$found" -ge "$max" ]; then break; fi
      found=$((found + 1)); ids="$ids $id"
    done < "$GAM_MOCK_FIXTURES/messages.csv"
    if [ "$found" -eq 1 ]; then noun=Message; else noun=Messages; fi
    printf '\rGot %s %s that matched query ((%s)) for %s...\r\n' "$found" "$noun" "$query" "$user" 1>&2
    if [ "$found" -eq 0 ]; then
      printf 'User: %s, Messages: 0, Not Trashed: No Messages matched%s\n' "$user" "$n" 1>&2
      rc=60; continue
    fi
    if [ "$max" -gt 0 ] && [ "$found" -gt "$max" ]; then
      printf 'User: %s, %s: %s, Not Trashed: Count %s exceeds maximum to Trash %s%s\n' "$user" "$noun" "$found" "$found" "$max" "$n" 1>&2
      rc=51; continue
    fi
    if [ -z "$doit" ]; then
      printf 'User: %s, %s: %s, Not Trashed: Use the "doit" argument to perform action%s\n' "$user" "$noun" "$found" "$n" 1>&2
      rc=51; continue
    fi
    echo "User: $user, Trash $found $noun$n"
    j=0
    for id in $ids; do
      j=$((j + 1))
      if [ "$found" -gt 1 ]; then m=" ($j/$found)"; else m=""; fi
      if [ -n "${GAM_MOCK_STATE:-}" ]; then mkdir -p "$GAM_MOCK_STATE/trashed"; : > "$GAM_MOCK_STATE/trashed/$id"; fi
      echo "  User: $user, Message: $id, Trashed$m"
    done
  done
  exit "$rc"
fi

# `gam print cros [query <QueryCrOS>] [fields <CrOSFieldNameList>] formatjson` -> GAM's CSV, a `deviceId` and a
# `JSON` column per device (gam/__init__.py:25281-25291, header :25505-25507; Builder: Find Chromebooks).
# Every device in mock_gam/cros.json, whatever the query or fields (approximate, as `print users`). Without
# formatjson, with quotechar or with any other option of the grammar's (`gam print cros`) it is refused.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "cros" ]; then
  shift 2; fj=""
  while [ $# -gt 0 ]; do
    case "$1" in
      query) need_value $# "QueryCrOS"; shift 2 ;;
      fields) need_value $# "CrOSFieldNameList"; [ -n "$2" ] || empty_arg "CrOSFieldNameList"; shift 2 ;;
      formatjson) fj=1; shift ;;
      *) not_modelled "print cros with $1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print cros without formatjson"
  print_formatjson deviceId cros.json
  exit 0
fi

# `gam print chromeprofiles filter user_email="<address>" fields <ChromeProfileFieldNameList> formatjson` -> GAM's CSV,
# `name`, `profileId` and a `JSON` column per profile (doPrintShowChromeProfiles, gam/__init__.py:26525-26592 at 7.48.30;
# a person's page, Security tab): the profiles in mock_gam/chrome_profiles.json signed in with that address, none the
# titles alone (exit 0). Only that filter is modelled (the Chrome Management API's own field name, the address quoted);
# any other filter or option, or no formatjson, is refused; a field outside the grammar's <ChromeProfileFieldName> is
# getFieldsList's invalid choice. GAM_MOCK_STATE/noscope/chromemanagement is an authorization with no Chrome Management
# scope (buildGAPIObject: NO_SCOPES_FOR_API_RC, 15, before any request); GAM_MOCK_STATE/denied/chromeprofiles the API's
# refusal, without the Profiles scope (entityActionFailedExit, ACTION_FAILED_RC, 50; Google's words approximate).
# Not modelled: whether the API matches the address in another case, and what an unreported profile lacks.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "chromeprofiles" ]; then
  shift 2; fj=""; owner=""
  while [ $# -gt 0 ]; do
    case "$1" in
      filter|filters) need_value $# "String"
        case "$2" in user_email=\"?*\") owner=${2#user_email=\"}; owner=${owner%\"} ;; *) not_modelled "print chromeprofiles filter $2" ;; esac
        case "$owner" in *\"*|*\\*|*\**|*[[:space:]]*) not_modelled "print chromeprofiles filter $2" ;; esac
        shift 2 ;;
      fields) need_value $# "ChromeProfileFieldNameList"; [ -n "$2" ] || empty_arg "ChromeProfileFieldNameList"
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          case "$field" in
            affiliationstate|annotatedlocation|annotateduser|attestationcredential|browserchannel|browserversion|deviceinfo|\
            displayname|extensioncount|firstenrollmenttime|identityprovider|lastactivitytime|lastpolicyfetchtime|\
            lastpolicysynctime|laststatusreporttime|name|osplatformtype|osplatformversion|osversion|policycount|profileid|\
            profilepermanentid|reportingdata|useremail|userid) ;;
            *) invalid_choice "$field" "affiliationstate|annotatedlocation|annotateduser|attestationcredential|browserchannel|browserversion|deviceinfo|displayname|extensioncount|firstenrollmenttime|identityprovider|lastactivitytime|lastpolicyfetchtime|lastpolicysynctime|laststatusreporttime|name|osplatformtype|osplatformversion|osversion|policycount|profileid|profilepermanentid|reportingdata|useremail|userid" ;;
          esac
        done
        shift 2 ;;
      formatjson) fj=1; shift ;;
      *) not_modelled "print chromeprofiles with $1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print chromeprofiles without formatjson"
  [ -n "$owner" ] || not_modelled "print chromeprofiles without a user_email filter"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/noscope/chromemanagement" ]; then
    printf '\nERROR: There are no scopes authorized for the API(s): Chrome Management API\n' 1>&2; exit 15
  fi
  printf 'Getting all Chrome Profiles that match query (user_email="%s")\n' "$owner" 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/chromeprofiles" ]; then
    printf '\nERROR: Chrome Profile: user_email="%s", Print Failed: Request had insufficient authentication scopes.\n' "$owner" 1>&2
    exit 50
  fi
  echo "name,profileId,JSON"
  while IFS= read -r record; do
    [ "$(json_text userEmail "$record")" = "$owner" ] || continue
    gam_row "$(json_text name "$record")" "$(json_text profileId "$record")" "$record"
  done < "$GAM_MOCK_FIXTURES/chrome_profiles.json"
  exit 0
fi

# `gam print mobile query email:<address> fields <MobileFieldNameList> formatjson` -> GAM's CSV, `resourceId` and a `JSON`
# column per device (doPrintMobileDevices, gam/__init__.py:34750-34891 at 7.48.30; the compromised-account check): the
# devices in mock_gam/mobile_devices.json with an owner the address starts, as the API's `email:` search matches a
# prefix (carol@example.com.au's phone answers carol@example.com), none the titles alone (exit 0). Only that
# query (_validateDeviceQuery: a field, a colon, a value, no `?`, else a usage error) and the grammar's field names;
# formatjson needs `resourceid` among them (its row is written from it). GAM_MOCK_STATE/denied/mobile is the API's
# refusal: ClientAPIAccessDeniedExit, the error then "Reauthentication is needed", API_ACCESS_DENIED_RC 12. Not modelled:
# Google's search beyond an owner's prefix.
# Bare (a named report run on Reports, plan F7a; GamGUI #178): every device, one column per field; `email` (and name) its
# first item (listLimit 1: `delimiter.join(mobile[attrib][0:listLimit])`), sort titles resourceId,deviceId,serialNumber,name,
# email,status first; none the titles alone, exit 0 (doPrintMobileDevices never sets 60). denied/mobile as below.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "mobile" ] && [ $# -eq 2 ]; then
  printf 'Getting all Mobile Devices\n' 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/mobile" ]; then
    printf '\nERROR: Not Authorized to access this resource/api\n\nERROR: Reauthentication is needed, please run\n\ngam oauth create\n' 1>&2
    exit 12
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/no_mobile" ]; then echo "resourceId"; exit 0; fi
  echo "resourceId,email,status,deviceCompromisedStatus,firstSync,lastSync,model,os,type"
  while IFS= read -r record; do
    owner0=$(printf '%s' "$record" | sed -n 's/.*"email": \["\([^"]*\)".*/\1/p')
    gam_row "$(json_text resourceId "$record")" "$owner0" "$(json_opt status "$record")" \
      "$(json_opt deviceCompromisedStatus "$record")" "$(json_opt firstSync "$record")" "$(json_opt lastSync "$record")" \
      "$(json_opt model "$record")" "$(json_opt os "$record")" "$(json_opt type "$record")"
  done < "$GAM_MOCK_FIXTURES/mobile_devices.json"
  exit 0
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "mobile" ]; then
  shift 2; fj=""; owner=""; fields=""; listlimit=1
  while [ $# -gt 0 ]; do
    case "$1" in
      listlimit) need_value $# "integer x>=-1"
        case "$2" in -1|[0-9]*) listlimit=$2 ;; *) usage_error "Invalid argument: Expected <integer x>=-1>" ;; esac
        [ "$listlimit" = 0 ] || [ "$listlimit" = 1 ] || not_modelled "print mobile listlimit $2"
        shift 2 ;;
      query) need_value $# "QueryMobile"
        case "$2" in *\?*|:*|*:) usage_error "Invalid Mobile Device query: $2" ;; email:?*) owner=${2#email:} ;;
          *:*) not_modelled "print mobile query $2" ;; *) usage_error "Invalid Mobile Device query: $2" ;; esac
        shift 2 ;;
      fields) need_value $# "MobileFieldNameList"; [ -n "$2" ] || empty_arg "MobileFieldNameList"; fields="$2"
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          case "$field" in
            adbstatus|applications|basebandversion|bootloaderversion|brand|buildnumber|defaultlanguage|developeroptionsstatus|\
            devicecompromisedstatus|deviceid|devicepasswordstatus|email|encryptionstatus|firstsync|hardware|hardwareid|imei|\
            kernelversion|lastsync|managedaccountisonownerprofile|manufacturer|meid|model|name|networkoperator|os|\
            otheraccountsinfo|privilege|releaseversion|resourceid|securitypatchlevel|serialnumber|status|supportsworkprofile|\
            type|unknownsourcesstatus|useragent|wifimacaddress) ;;
            *) invalid_choice "$field" "MobileFieldName" ;;
          esac
        done
        shift 2 ;;
      formatjson) fj=1; shift ;;
      *) not_modelled "print mobile with $1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print mobile without formatjson"
  [ -n "$owner" ] || not_modelled "print mobile without an email: query"
  case ",$fields," in *,resourceid,*) ;; *) not_modelled "print mobile formatjson without resourceid (GAM's row needs it)" ;; esac
  printf 'Getting all Mobile Devices that match query (email:%s)\n' "$owner" 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/mobile" ]; then
    printf '\nERROR: Not Authorized to access this resource/api\n\nERROR: Reauthentication is needed, please run\n\ngam oauth create\n' 1>&2
    exit 12
  fi
  echo "resourceId,JSON"
  while IFS= read -r record; do
    case "$record" in *"\"$owner"*)
      # cleanJSON(mobile, listLimit=listLimit): GAM's default of 1 cuts a shared device's owners to the first, in the row it prints.
      if [ "$listlimit" = 1 ]; then record=$(printf '%s' "$record" | sed -E 's/("email": \["[^"]*")(, "[^"]*")*\]/\1]/'); fi
      gam_row "$(json_text resourceId "$record")" "$record" ;;
    esac   # a prefix, as the API's
  done < "$GAM_MOCK_FIXTURES/mobile_devices.json"
  exit 0
fi

# `gam block|delete deviceuser devices/<id>/deviceUsers/<id>` (doBlockCIDeviceUser, doDeleteCIDeviceUser:
# _performCIDeviceUserAction, gam/__init__.py:32740-32790 at 7.48.30; the compromised-account plan's computer step): one
# device user by its name, which GAM takes without `doit` (getCIDeviceUserEntity, DEVICE_USERNAME_PATTERN); a name not of
# that form is invalidArgumentExit, exit 2. The service first, as `print devices` and before any argument (denied 12, a dead
# key 12, noscope 73: buildGAPICIDeviceServiceObject before getString in getCIDeviceUserEntity). A device user in
# mock_gam/ci_devices.json: "Device User: <name>, Blocked" (or "Deleted"), then the operation GAM shows, done; kept in
# GAM_MOCK_STATE/deviceusers, so `print devices` shows it blocked, or the person gone from it. One deleted already, or not
# in the fixture: the API's notFound, entityUnknownWarning, "Device User: <name>, Does not exist", exit 56.
# GAM_MOCK_STATE/refused/deviceusers: the API's failedPrecondition, entityActionFailedWarning, exit 50 (Google's words
# approximate). Not modelled: `doit`, a `query:`, the other actions (approve, wipe, cancelwipe), an operation not done at once.
if { [ "${1:-}" = "block" ] || [ "${1:-}" = "delete" ]; } && [ "${2:-}" = "deviceuser" ]; then
  verb=$1
  denied='ERROR: API access Denied\nPlease make sure the Service Account Client ID: 1 is authorized for the appropriate API or scopes: Cloud Identity API - Devices\n\nRun: gam user admin@example.com update serviceaccount\n'
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/devices" ]; then printf "\n$denied" 1>&2; exit 12; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/badkey/devices" ]; then
    printf "\nERROR: Authentication Token Error - invalid_grant: Invalid JWT Signature\n\n$denied" 1>&2; exit 12
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/noscope/devices" ]; then
    printf 'User: admin@example.com, Cloud Identity API - Devices Service/App not enabled\n' 1>&2; exit 73
  fi
  # buildGAPICIDeviceServiceObject: `if not ci: sys.exit(GM.Globals[GM.SYSEXITRC])`, and handleOAuthTokenError drops a
  # REFRESH_PERM_ERRORS refusal without a word or a code: exit 0, nothing done, nothing said.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/quiet/devices" ]; then exit 0; fi
  [ $# -ge 3 ] || missing_arg "DeviceUserEntity"
  [ $# -eq 3 ] || not_modelled "$verb deviceuser with $4"
  name=$3
  case "$name" in [Qq][Uu][Ee][Rr][Yy]:*|id|name) not_modelled "$verb deviceuser $name" ;; esac
  printf '%s' "$name" | grep -Eq '^(devices/.+)/(deviceUsers/.+)$' || invalid_arg "Expected <devices/<String>/deviceUsers/<String>>"
  sfile="${GAM_MOCK_STATE:-/nonexistent}/deviceusers/$(printf '%s' "$name" | tr '/' '_')"
  if ! grep -qF "\"name\": \"$name\"" "$GAM_MOCK_FIXTURES/ci_devices.json" || [ "$(cat "$sfile" 2>/dev/null)" = DELETED ]; then
    does_not_exist "Device User" "$name"
  fi
  case "$verb" in block) done_word=Blocked; failed_word="Block Failed" ;; *) done_word=Deleted; failed_word="Delete Failed" ;; esac
  # Google's operation not done yet: entityActionPerformedMessage, Msg.ACTION_IN_PROGRESS, exit 0 (_performCIDeviceUserAction). It
  # isn't done, whatever the word before it says.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/queued/deviceusers" ]; then
    printf 'Device User: %s, %s: Action %s in progress\n  done: False\n' "$name" "$done_word" "$verb"
    exit 0
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/refused/deviceusers" ]; then
    printf 'Device User: %s, %s: Precondition check failed.\n' "$name" "$failed_word" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/deviceusers"
    case "$verb" in block) echo BLOCKED > "$sfile" ;; *) echo DELETED > "$sfile" ;; esac
  fi
  printf 'Device User: %s, %s\n  done: True\n' "$name" "$done_word"
  exit 0
fi

# `gam print devices query email:<address> fields <DeviceFieldNameList> userfields <DeviceUserFieldNameList> formatjson` ->
# GAM's CSV, `name` and a `JSON` column per device (doPrintCIDevices, gam/__init__.py:32609-32780 at 7.48.30; the compromised-
# account check's computers): the devices in mock_gam/ci_devices.json with a user the address starts, as Google's `email:`
# device search matches a prefix (carol@example.com.au's PC answers carol@example.com), each with its users (GAM's default
# lists them and attaches each to its device); none is the titles alone (exit 0). The service account impersonates the
# admin, and GAM builds that before it reads an argument, checking its own scope list before it asks Google:
# GAM_MOCK_STATE/denied/devices is a service account scope list without the API (getSvcAcctCredentials:
# SvcAcctAPIAccessDeniedExit, API_ACCESS_DENIED_RC 12), which wins over GAM_MOCK_STATE/noscope/devices, the scope not
# delegated (handleOAuthTokenError with softErrors: userServiceNotEnabledWarning for the admin, SERVICE_NOT_APPLICABLE_RC
# 73); GAM_MOCK_STATE/badkey/devices a dead key (an invalid_grant handleOAuthTokenError doesn't know: "Authentication Token
# Error", then APIAccessDeniedExit, 12). Then only that query (_validateDeviceQuery: a field, a colon, a value, no `?`,
# else GAM's usage error) and the grammar's field names (getFieldsList: an invalid choice, GAM's list sorted); the app's
# own fields only, as the fixture holds them (GAM fetches only the fields named). Not modelled: Google's search beyond a
# user's prefix, the views (company, personal), and the other options.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "devices" ]; then
  # As `block deviceuser`: a refused token, exit 0 with no word. A real none still prints its header.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/quiet/devices" ]; then exit 0; fi
  denied='ERROR: API access Denied\nPlease make sure the Service Account Client ID: 1 is authorized for the appropriate API or scopes: Cloud Identity API - Devices\n\nRun: gam user admin@example.com update serviceaccount\n'
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/devices" ]; then printf "\n$denied" 1>&2; exit 12; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/badkey/devices" ]; then
    printf "\nERROR: Authentication Token Error - invalid_grant: Invalid JWT Signature\n\n$denied" 1>&2; exit 12
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/noscope/devices" ]; then
    printf 'User: admin@example.com, Cloud Identity API - Devices Service/App not enabled\n' 1>&2; exit 73
  fi
  shift 2; fj=""; owner=""; dwant=" "; uwant=" "
  while [ $# -gt 0 ]; do
    word=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '_')
    case "$word" in
      query) need_value $# "QueryDevice"
        bad="Invalid Device query \"$2\"; it must be if the form \"field:value\" and must not contain a \"?\""
        case "$2" in *\?*|:*|*:) usage_error "$bad" ;; email:?*) owner=${2#email:} ;;
          *:*) not_modelled "print devices query $2" ;; *) usage_error "$bad" ;; esac
        shift 2 ;;
      fields) need_value $# "DeviceFieldNameList"; [ -n "$2" ] || empty_arg "DeviceFieldNameList"
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          case "$field" in
            androidspecificattributes|assettag|basebandversion|bootloaderversion|brand|buildnumber|compromisedstate|createtime|\
            deviceid|devicetype|enableddeveloperoptions|enabledusbdebugging|encryptionstate|endpointverificationspecificattributes|\
            hostname|imei|kernelversion|lastsynctime|managementstate|manufacturer|meid|model|name|networkoperator|osversion|\
            otheraccounts|ownertype|releaseversion|securitypatchtime|serialnumber|unifieddeviceid|wifimacaddresses) dwant="$dwant$field " ;;
            *) invalid_choice "$field" "androidspecificattributes|assettag|basebandversion|bootloaderversion|brand|buildnumber|compromisedstate|createtime|deviceid|devicetype|enableddeveloperoptions|enabledusbdebugging|encryptionstate|endpointverificationspecificattributes|hostname|imei|kernelversion|lastsynctime|managementstate|manufacturer|meid|model|name|networkoperator|osversion|otheraccounts|ownertype|releaseversion|securitypatchtime|serialnumber|unifieddeviceid|wifimacaddresses" ;;
          esac
        done
        shift 2 ;;
      userfields) need_value $# "DeviceUserFieldNameList"; [ -n "$2" ] || empty_arg "DeviceUserFieldNameList"
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          case "$field" in
            compromisedstate|createtime|firstsynctime|languagecode|lastsynctime|managementstate|name|passwordstate|useragent|useremail) uwant="$uwant$field " ;;
            *) invalid_choice "$field" "compromisedstate|createtime|firstsynctime|languagecode|lastsynctime|managementstate|name|passwordstate|useragent|useremail" ;;
          esac
        done
        shift 2 ;;
      formatjson) fj=1; shift ;;
      *) not_modelled "print devices with $1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print devices without formatjson"
  [ -n "$owner" ] || not_modelled "print devices without an email: query"
  for f in devicetype model manufacturer osversion hostname serialnumber ownertype managementstate compromisedstate createtime lastsynctime; do
    case "$dwant" in *" $f "*) ;; *) not_modelled "print devices without field $f (the fixture holds it; GAM fetches only the fields named)" ;; esac
  done
  for f in name useremail createtime firstsynctime lastsynctime managementstate; do
    case "$uwant" in *" $f "*) ;; *) not_modelled "print devices without user field $f (the fixture holds it; GAM fetches only the fields named)" ;; esac
  done
  printf 'Getting all Devices that match query (email:%s), may take some time on a large Google Workspace Account...\n' "$owner" 1>&2
  n=$(grep -c "\"userEmail\": \"$owner" "$GAM_MOCK_FIXTURES/ci_devices.json" || true)
  printf 'Got %s Devices...\n' "$n" 1>&2
  printf 'Getting all Device Users that match query (email:%s), may take some time on a large Google Workspace Account...\n' "$owner" 1>&2
  printf 'Got %s Device Users...\n' "$n" 1>&2
  echo "name,JSON"
  while IFS= read -r record; do
    case "$record" in *"\"userEmail\": \"$owner"*) ;; *) continue ;; esac   # a prefix, as the API's
    # A device user `block deviceuser` blocked shows BLOCKED; one `delete deviceuser` deleted is gone (GAM_MOCK_STATE/deviceusers).
    for user in $(printf '%s' "$record" | grep -o '"name": "devices/[^"]*/deviceUsers/[^"]*"' | sed 's/^"name": "//; s/"$//'); do
      sfile="${GAM_MOCK_STATE:-/nonexistent}/deviceusers/$(printf '%s' "$user" | tr '/' '_')"
      [ -f "$sfile" ] || continue
      case "$(cat "$sfile")" in
        BLOCKED) record=$(printf '%s' "$record" | sed "s#\"managementState\": \"[A-Z_]*\", \"name\": \"$user\"#\"managementState\": \"BLOCKED\", \"name\": \"$user\"#") ;;
        DELETED) case "$record" in *"\"name\": \"$user\", \"userEmail\": \"$owner"*) record="" ;; esac ;;   # the person gone from it
      esac
    done
    [ -n "$record" ] && gam_row "$(json_text name "$record")" "$record"
  done < "$GAM_MOCK_FIXTURES/ci_devices.json"
  exit 0
fi

# `gam print tokens` and `gam user <u> print tokens` -> GAM's CSV `user,clientId,displayText,anonymous,nativeApp,userKey,scopes`
# (_printShowTokens, gam/__init__.py:74326-74533 at 7.48.30; Incident's connected apps and Check Account): the grants in
# mock_gam/tokens.csv, for every account but the suspended ones (GAM's default entity, all users), or that account's,
# a row per grant, the scopes space-joined (csv_output_field_delimiter's default); an account with none writes no row. An
# address that isn't a user is entityUnknownWarning: "User: <u>, Does not exist", ENTITY_DOES_NOT_EXIST_RC 56, outside the
# domain "Service not applicable/Does not exist", 73. GAM_MOCK_STATE/denied/tokens is ClientAPIAccessDeniedExit, 12. No option is modelled.
# `gam print tokens users <a,b,...>` (audit runs, plan F3): those accounts' grants, suspended ones included (`users` is
# convertEntityToList: no suspension filter; _printShowTokens, 7.52.04 :74517-74640), each announced ("Getting Access Tokens
# for <u> (i/N)"), the same CSV. An address the directory doesn't hold, or GAM_MOCK_STATE/tokens_gone/<u>, is
# entityUnknownWarning: "User: <u>, Does not exist (i/N)", 56 at the end (73, "Service not applicable", outside the domain),
# the rest read. GAM_MOCK_STATE/denied/tokens is ClientAPIAccessDeniedExit, 12. GamGUI's handler at db579c7.
# Ported from GamGUI's mock (#154).
# `all users print forward [enabledonly]` and `all users print delegates [shownames]` (printShowForward, printShowDelegates, read
# from the vendored 7.52.03 build): Reports' domain-wide mail review. Every active user (isSuspended=False), one at a time:
#   - a refused token GAM drops without a word (buildGAPIServiceObject, then `if not gmail: continue`): nothing for that user,
#     not even its "Getting" line ($GAM_MOCK_STATE/quiet/<u>);
#   - else "Getting Forward Enabled for <u> (i/N)" or "Getting all Delegates for <u> (i/N)" on stderr (printGetting…ForWhom,
#     the count only past one user), then Gmail off is "User: <u>, Gmail Service/App not enabled (i/N)" after it
#     (userGmailServiceNotEnabledWarning, $GAM_MOCK_STATE/nogmail/<u>), the last code set standing;
#   - the CSV once every user is read: forward's `User,forwardEnabled,forwardTo,disposition` (enabledonly: only those on),
#     delegates' `User,delegateAddress,delegationStatus`, `User,delegateName,…` with shownames (a delegate the Directory
#     can't name keeps its address, _getDelegateName). The header line even with no row.
if [ "${1:-}" = "all" ] && [ "${2:-}" = "users" ] && [ "${3:-}" = "print" ] \
   && { [ "${4:-}" = "forward" ] || [ "${4:-}" = "delegates" ]; }; then
  what=$4; shift 4; enabledonly=""; shownames=""
  while [ $# -gt 0 ]; do
    case "$what:$(lower "$1")" in
      forward:enabledonly) enabledonly=1; shift ;;
      delegates:shownames) shownames=1; shift ;;
      *) not_modelled "all users print $what with $1" ;;
    esac
  done
  users=$(grep -vF '"suspended": true' "$GAM_MOCK_FIXTURES/print_users.json" \
    | sed -n 's/.*"primaryEmail": "\([^"]*\)".*/\1/p' | LC_ALL=C sort)
  count=$(printf '%s\n' "$users" | grep -c . || true)
  printf 'Getting all Users that match query (isSuspended=False isGuest=False), may take some time on a large Google Workspace Account...\n' 1>&2
  [ "$count" -le 1 ] || printf '\rGot 1 User...' 1>&2; printf '\rGot %s Users...\r\n' "$count" 1>&2
  rows=""; rc=0; i=0
  for user in $users; do
    i=$((i + 1))
    if [ "$count" -gt 1 ]; then n=" ($i/$count)"; else n=""; fi
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/quiet/$user" ]; then continue; fi
    if [ "$what" = forward ]; then
      printf 'Getting Forward Enabled for %s%s\n' "$user" "$n" 1>&2
    else
      printf 'Getting all Delegates for %s%s\n' "$user" "$n" 1>&2
    fi
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
      printf 'User: %s, Gmail Service/App not enabled%s\n' "$user" "$n" 1>&2
      rc=73; continue
    fi
    if [ "$what" = forward ]; then
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/forward/$user" ]; then
        row="$user,$(cat "$GAM_MOCK_STATE/forward/$user")"
      else
        case "$user" in
          carol@example.com) row="$user,True,carol.home@example.org,leaveInInbox" ;;
          *) row="$user,False,," ;;
        esac
      fi
      case "$row" in "$user,True,"*) ;; *) [ -n "$enabledonly" ] && continue ;; esac
      rows="$rows$row
"
    else
      for d in $(delegates_of "$user"); do
        if [ -n "$shownames" ]; then
          name=$(sed -n "s/.*\"primaryEmail\": \"$d\", \"name\": {\"givenName\": \"\([^\"]*\)\", \"familyName\": \"\([^\"]*\)\".*/\1 \2/p" \
            "$GAM_MOCK_FIXTURES/print_users.json")
          rows="$rows$user,${name:-$d},$d,accepted
"
        else
          rows="$rows$user,$d,accepted
"
        fi
      done
    fi
  done
  if [ "$what" = forward ]; then
    echo "User,forwardEnabled,forwardTo,disposition"
  elif [ -n "$shownames" ]; then
    echo "User,delegateName,delegateAddress,delegationStatus"
  else
    echo "User,delegateAddress,delegationStatus"
  fi
  printf '%s' "$rows"
  exit "$rc"
fi

if [ "${1:-}" = "print" ] && [ "${2:-}" = "tokens" ] && [ "${3:-}" = "users" ]; then
  [ $# -eq 4 ] && [ -n "$4" ] || not_modelled "print tokens users with other than one list"
  listed=$(lower "$4" | tr ',' ' ')
  count=$(printf '%s' "$listed" | wc -w | tr -d ' ')
  i=0; rc=0; gone=""
  for user in $listed; do
    i=$((i + 1))
    printf 'Getting Access Tokens for %s (%s/%s)\n' "$user" "$i" "$count" 1>&2
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/tokens" ]; then
      printf '\nERROR: Not Authorized to access this resource/api\n' 1>&2; exit 12
    fi
    if ! in_directory "$user" || { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/tokens_gone/$user" ]; }; then
      case "$user" in *@example.com) printf 'User: %s, Does not exist (%s/%s)\n' "$user" "$i" "$count" 1>&2; rc=56 ;;
        *) printf 'User: %s, Service not applicable/Does not exist (%s/%s)\n' "$user" "$i" "$count" 1>&2; [ "$rc" = 56 ] || rc=73 ;; esac
      gone="$gone $user"
    fi
  done
  head -n 1 "$GAM_MOCK_FIXTURES/tokens.csv"
  tail -n +2 "$GAM_MOCK_FIXTURES/tokens.csv" | while IFS= read -r line; do
    user=${line%%,*}
    case "$gone " in *" $user "*) continue ;; esac   # an account GAM couldn't read has no row
    case " $listed " in *" $user "*) printf '%s\n' "$line" ;; esac
  done
  exit $rc
fi
# Ported from GamGUI's mock (#200): the one-person read the parallel connected-apps read runs per person.
# `gam user <u> print tokens` -> GAM's CSV (_printShowTokens), the grants in tokens.csv of that account; an account with none writes the
# header and no row. An address that isn't a user is entityUnknownWarning: "User: <u>, Does not exist", 56; outside the domain "Service
# not applicable", 73. GAM_MOCK_STATE/denied/tokens is ClientAPIAccessDeniedExit, 12. No option is modelled.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && { [ "${4:-}" = "tokens" ] || [ "${4:-}" = "token" ]; }; then
  owner=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  [ $# -eq 4 ] || not_modelled "print tokens with $5"
  # _printShowTokens at the 7.52.05 tag: the person is announced (printGettingEntityItemForWhom, 74648) before the API call,
  # as `print tokens` does for every account (failure-log 2026-10-30). A refused admin token is ClientAPIAccessDeniedExit,
  # API_ACCESS_DENIED_RC 12, before writeCSVfile: no titles. A person who doesn't exist is entityUnknownWarning, then the
  # titles as usual and 56 (73 outside the domain).
  printf 'Getting Access Tokens for %s\n' "$owner" 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/tokens" ]; then
    printf '\nERROR: Not Authorized to access this resource/api\n\nERROR: Reauthentication is needed, please run\n\ngam oauth create\n' 1>&2
    exit 12
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/tokens_gone/$owner" ]; then   # deleted mid-read
    printf 'User: %s, Does not exist\n' "$owner" 1>&2; head -n 1 "$GAM_MOCK_FIXTURES/tokens.csv"; exit 56
  fi
  if ! in_directory "$owner"; then
    case "$owner" in
      *@example.com) printf 'User: %s, Does not exist\n' "$owner" 1>&2; head -n 1 "$GAM_MOCK_FIXTURES/tokens.csv"; exit 56 ;;
      *) printf 'User: %s, Service not applicable/Does not exist\n' "$owner" 1>&2; head -n 1 "$GAM_MOCK_FIXTURES/tokens.csv"; exit 73 ;;
    esac
  fi
  head -n 1 "$GAM_MOCK_FIXTURES/tokens.csv"
  tail -n +2 "$GAM_MOCK_FIXTURES/tokens.csv" | while IFS= read -r line; do
    if [ "${line%%,*}" = "$owner" ]; then printf '%s\n' "$line"; fi
  done
  exit 0
fi

if { [ "${1:-}" = "print" ] && { [ "${2:-}" = "tokens" ] || [ "${2:-}" = "token" ]; }; } \
    || { [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && { [ "${4:-}" = "tokens" ] || [ "${4:-}" = "token" ]; }; }; then
  if [ "$1" = "user" ]; then owner=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]'); [ $# -eq 4 ] || not_modelled "print tokens with $5"
  else owner=""; [ $# -eq 2 ] || not_modelled "print tokens with $3"; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/tokens" ]; then
    printf '\nERROR: Not Authorized to access this resource/api\n\nERROR: Reauthentication is needed, please run\n\ngam oauth create\n' 1>&2
    exit 12
  fi
  if [ -n "$owner" ] && ! in_directory "$owner"; then
    echo "user,clientId,displayText,anonymous,nativeApp,userKey,scopes"
    case "$owner" in
      *@example.com) printf 'User: %s, Does not exist\n' "$owner" 1>&2; exit 56 ;;
      *) printf 'User: %s, Service not applicable/Does not exist\n' "$owner" 1>&2; exit 73 ;;
    esac
  fi
  suspended=$(grep -F '"suspended": true' "$GAM_MOCK_FIXTURES/print_users.json" | sed -n 's/.*"primaryEmail": "\([^"]*\)".*/\1/p')
  head -n 1 "$GAM_MOCK_FIXTURES/tokens.csv"
  tail -n +2 "$GAM_MOCK_FIXTURES/tokens.csv" | while IFS= read -r line; do
    user=${line%%,*}
    if [ -n "$owner" ]; then [ "$user" = "$owner" ] || continue
    else case " $suspended " in *" $user "*) continue ;; esac; fi
    printf '%s\n' "$line"
  done
  exit 0
fi

# Ported from GamGUI's mock (#175).
# `gam user <email> create|add license <SKUIDList>`, `update license <NewSKUID> [from] <OldSKUID>`, `delete license
# <SKUIDList>` (8527-8530; getLicenseParameters, _createLicenses, updateLicense, _deleteLicenses at the 7.52.04 tag). Only
# the `nv:<productId>:<skuId>` spelling the app sends is modelled; getProductAndSKU splits it at the first `:`. Google's
# refusals are entityActionFailedWarning, ACTION_FAILED_RC: a seat they already hold (duplicate), none left
# (conditionNotMet: GAM_MOCK_STATE/no_seats), a SKU the domain has no subscription to (not in license_skus.csv), a seat
# they don't hold (notFound), and a swap to a SKU that isn't the old one's product's. An address Google doesn't know is
# entityUnknownWarning, ENTITY_DOES_NOT_EXIST_RC. With GAM_MOCK_STATE the seats change: `print licenses` lists what's left.
license_seat() {  # <nv:P:S>: sets lic_product and lic_sku, or refuses as GAM would
  case "$1" in
    nv:*) lic_rest=${1#nv:}; lic_product=${lic_rest%%:*}; lic_sku=${lic_rest#*:}
          { [ "$lic_rest" != "$lic_product" ] && [ -n "$lic_product" ] && [ -n "$lic_sku" ]; } \
            || invalid_choice "$1" "SKUID" ;;
    *) not_modelled "a SKU not spelled nv:<productId>:<skuId>" ;;
  esac
}
seats_file() {  # the seats `print licenses` lists: the kept copy once a write changed them
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/licenses.csv" ]; then echo "$GAM_MOCK_STATE/licenses.csv"
  else echo "$GAM_MOCK_FIXTURES/licenses.csv"; fi
}
seat_known() {  # a SKU the domain subscribes to (license_skus.csv): one with no seat assigned too
  awk -F, -v p="$1" -v s="$2" 'NR > 1 && $1 == p && $3 == s { f = 1 } END { exit !f }' "$GAM_MOCK_FIXTURES/license_skus.csv"
}
seat_held() { awk -F, -v u="$1" -v p="$2" -v s="$3" 'NR > 1 && $1 == u && $2 == p && $4 == s { f = 1 } END { exit !f }' "$(seats_file)"; }
seat_failed() {  # <user> <sku> <Add|Update|Delete> <reason>
  printf 'User: %s, License: %s, %s Failed: %s\n' "$1" "$2" "$3" "$4" 1>&2
  exit 50
}
seats_keep() { [ -z "${GAM_MOCK_STATE:-}" ] || [ -e "$GAM_MOCK_STATE/licenses.csv" ] || cp "$GAM_MOCK_FIXTURES/licenses.csv" "$GAM_MOCK_STATE/licenses.csv"; }
seat_drop() {  # <user> <product> <sku>
  seats_keep; [ -n "${GAM_MOCK_STATE:-}" ] || return 0
  awk -F, -v u="$1" -v p="$2" -v s="$3" '!(NR > 1 && $1 == u && $2 == p && $4 == s)' "$GAM_MOCK_STATE/licenses.csv" > "$GAM_MOCK_STATE/licenses.tmp"
  mv "$GAM_MOCK_STATE/licenses.tmp" "$GAM_MOCK_STATE/licenses.csv"
}
seat_add() {  # <user> <product> <sku>: the names as the subscription gives them
  seats_keep; [ -n "${GAM_MOCK_STATE:-}" ] || return 0
  awk -F, -v u="$1" -v p="$2" -v s="$3" 'NR > 1 && $1 == p && $3 == s { print u "," p "," $2 "," s "," $4; exit }' \
    "$GAM_MOCK_FIXTURES/license_skus.csv" >> "$GAM_MOCK_STATE/licenses.csv"
}
if [ "${1:-}" = "user" ] && [ "${4:-}" = "license" ]; then
  case "${3:-}" in add|create|update|delete) ;; *) not_modelled "license $3" ;; esac
  lic_user=$(lower "$2"); lic_verb=$3; shift 4
  [ $# -ge 1 ] || missing_arg "$([ "$lic_verb" = update ] && echo SKUID || echo SKUIDList)"
  case "$1" in *,*) [ "$lic_verb" = update ] || not_modelled "more than one SKU" ;; esac
  license_seat "$1"; shift
  new_product=$lic_product; new_sku=$lic_sku
  if [ "$lic_verb" = update ]; then
    [ "${1:-}" != "from" ] || shift
    [ $# -ge 1 ] || missing_arg "SKUID"
    license_seat "$1"; shift
  fi
  for arg in "$@"; do
    case "$arg" in
      product|productid|preview|actioncsv) not_modelled "license with $arg" ;;
      archive) [ "$lic_verb" = update ] && not_modelled "license with archive" ;;
    esac
    usage_error "Unknown argument: $arg"
  done
  known_user "$lic_user" || does_not_exist "User" "$lic_user"
  case "$lic_verb" in
    add|create)
      seat_known "$new_product" "$new_sku" || seat_failed "$lic_user" "$new_sku" "Add" "Invalid sku: $new_sku"
      ! seat_held "$lic_user" "$new_product" "$new_sku" \
        || seat_failed "$lic_user" "$new_sku" "Add" "User already has a license for the specified product and SKU"
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/no_seats" ]; then
        seat_failed "$lic_user" "$new_sku" "Add" "Conditional check failed. There aren't enough available licenses for the specified product and SKU."
      fi
      seat_add "$lic_user" "$new_product" "$new_sku"
      echo "User: $lic_user, License: $new_sku, Added" ;;
    update)   # the product is the old SKU's (updateLicense): the new one must be a SKU of it
      seat_held "$lic_user" "$lic_product" "$lic_sku" \
        || seat_failed "$lic_user" "$lic_sku" "Update" "User does not have a license for specified sku and product"
      seat_known "$lic_product" "$new_sku" || seat_failed "$lic_user" "$lic_sku" "Update" "Invalid sku: $new_sku"
      ! seat_held "$lic_user" "$lic_product" "$new_sku" \
        || seat_failed "$lic_user" "$lic_sku" "Update" "User already has a license for the specified product and SKU"
      seat_drop "$lic_user" "$lic_product" "$lic_sku"; seat_add "$lic_user" "$lic_product" "$new_sku"
      echo "User: $lic_user, License: $new_sku, Updated, From: $lic_sku" ;;
    delete)
      seat_held "$lic_user" "$new_product" "$new_sku" \
        || seat_failed "$lic_user" "$new_sku" "Delete" "User does not have a license for specified sku and product"
      seat_drop "$lic_user" "$new_product" "$new_sku"
      echo "User: $lic_user, License: $new_sku, Deleted" ;;
  esac
  exit 0
fi

# `gam print licenses` (audit runs, plan F3) -> GAM's CSV `userId,productId,productDisplay,skuId,skuDisplay` (doPrintLicenses,
# 7.52.04 :40620-40739): every seat, userId lowercased, the display names from GAM's own table (gamlib/glskus.py:
# productIdToDisplayName, skuIdToDisplayName). Data: mock_gam/licenses.csv (left@example.com holds a seat and isn't in the
# directory; bob@, suspended, holds two). Only the bare command is modelled: the app names no product or SKU, and gam.cfg's
# license_skus is unset in the private config dir. With none named GAM lists every product it knows (getSortedProductList)
# and passes over one Google refuses (invalid, forbidden, invalidArgument) WITHOUT a word or a code (`suppressErrorMsg`):
# GAM_MOCK_STATE/licenses_silent is every product refused, the titles alone and exit 0; licenses_partial is Google Vault
# refused, the other seats and exit 0, nothing to tell it from a whole read. GAM_MOCK_STATE/nolicensing is an admin token
# without the License Manager scope (buildGAPIObject: NO_SCOPES_FOR_API_RC, 15, before any read). GamGUI's handler at 086d2f8.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "licenses" ]; then
  [ $# -eq 2 ] || not_modelled "print licenses with $3"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nolicensing" ]; then
    printf '\nERROR: There are no scopes authorized for the API(s): License Manager API\n' 1>&2
    exit 15
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/licenses_silent" ]; then
    head -n 1 "$(seats_file)"
    exit 0
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/licenses_partial" ]; then
    grep -v ',Google-Vault,' "$(seats_file)"
    exit 0
  fi
  cat "$(seats_file)"
  exit 0
fi

# Audit runs' shared drive members (plan F3), as doPrintShowSharedDrives (printShowSharedDrives, 7.52.04 :71266-71438) and
# doPrintShowSharedDriveACLs (printShowSharedDriveACLs, :71617-71877) print them: both as the admin with domain admin access
# (the `User` column, no `role`), one row per drive or permission, sorted by drive name. Data: shared_drives.json (one drive a
# line) and shared_drive_acls.tsv (drive id, a permission as Drive returns a shared drive's own: users and groups only, each
# permissionDetails row its own, `domain` set from the address by _mapDrivePermissionNames). Only the shapes the app sends are
# modelled. GAM_MOCK_STATE/nodrives is a domain with no shared drive: the titles and NO_ENTITIES_FOUND_RC (60).
# GAM_MOCK_STATE/denied/drives is drives.list refused: entityActionFailedWarning, the titles alone, exit 50.
# GAM_MOCK_STATE/acl_dropped/<drive id> is a drive whose permissions.list Google refused: printShowSharedDriveACLs passes
# fileNotFound, forbidden, insufficient*Permissions, internalError, unknownError and invalid WITHOUT a word or a code, so the
# drive is simply missing from the table, exit 0; with every drive dropped, the table is empty and GAM sets 60 as for none.
# GAM_MOCK_STATE/drive_token_silent is a service-account token Google refuses with one of REFRESH_PERM_ERRORS:
# buildGAPIServiceObject -> handleOAuthTokenError(softErrors) returns None with no word, the loop `continue`s before the none
# check, so both reads write their titles alone and exit 0 (printShowSharedDrives, printShowSharedDriveACLs, the 7.52.04 tag).
# GamGUI's handlers at 73498c4 (#176).
drives_admin() { printf 'admin@example.com'; }
# Ported from GamGUI's mock (#185).
# The drives' permissions: the fixture, or under GAM_MOCK_STATE the copy a member change (roadmap 4.7) made, so every read
# after a write sees it.
drive_acls_file() {
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/drive_acls.tsv" ]; then printf '%s' "$GAM_MOCK_STATE/drive_acls.tsv"
  else printf '%s' "$GAM_MOCK_FIXTURES/shared_drive_acls.tsv"; fi
}
drives_refused() {  # <titles>
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/drive_token_silent" ]; then printf '%s\n' "$1"; exit 0; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/drives" ]; then
    printf 'User: %s, Shared Drive: , Print Failed: The user does not have sufficient permissions\n' "$(drives_admin)" 1>&2
    printf '%s\n' "$1"; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nodrives" ]; then printf '%s\n' "$1"; exit 60; fi
}
if [ "${1:-}" = "print" ] && [ "${2:-}" = "shareddrives" ] && [ $# -eq 2 ]; then
  # Bare (a named report run on Reports, plan F7a; GamGUI #178): each drive flattened (fields='*'), User,id,name first; the
  # fixture's fields only. showOrgUnitPaths defaults on with admin access, so GAM first reads the org units with the admin
  # token (getOrgUnitIdToPathMap) and adds `orgUnit`, the path, or Unknown for an ID that read didn't list.
  # GAM_MOCK_STATE/orgs_failed is that read failing: _getOrgUnits warns and returns None, which the map then iterates: a
  # traceback, exit 1, no CSV.
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/orgs_failed" ]; then
    printf 'Organizational Unit: /, Failed: Does not exist\nTraceback (most recent call last):\nTypeError: '"'"'NoneType'"'"' object is not iterable\n' 1>&2
    exit 1
  fi
  drives_refused 'User,id,name'
  printf 'User,id,name,createdTime,hidden,orgUnit,orgUnitId\n'
  while IFS= read -r record || [ -n "$record" ]; do
    [ -n "$record" ] || continue
    hid=$(printf '%s' "$record" | sed -n 's/.*"hidden": \([a-z]*\).*/\1/p')
    sd_ou=$(json_opt orgUnitId "$record")
    sd_path=$(org_units | sed -n "${sd_ou#03ph8a2z}p")
    gam_row "$(drives_admin)" "$(json_text id "$record")" "$(json_text name "$record")" "$(json_opt createdTime "$record")" \
      "$( [ "$hid" = true ] && echo True || echo False)" "${sd_path:-Unknown}" "$sd_ou"
  done < "$GAM_MOCK_FIXTURES/shared_drives.json"
  exit 0
fi
if [ "${1:-}" = "print" ] && { [ "${2:-}" = "shareddriveacls" ] || [ "${2:-}" = "shareddriveorganizers" ]; } && [ $# -eq 2 ]; then
  # Bare (named reports run on Reports, plan F7a; GamGUI #178), from the same data. shareddriveacls: one row per drive, its
  # permissions flattened (flattenJSON writes the list's length, `permissions`, then permissions.N.emailAddress/role/type), a
  # drive with no permission left out (shownopermissionsdrives defaults false). shareddriveorganizers: id,name,organizers,
  # createdTime, every drive, `organizers` its FIRST user organizer in the primary domain with an address (oneOrganizer
  # defaults True), blank for none. Both drop a drive whose permissions Google refused (acl_dropped) without a word, set 60
  # when no drive is left, sort by name.
  if [ "$2" = "shareddriveorganizers" ]; then drives_refused 'id,name,organizers,createdTime'
  else drives_refused 'User,id,name,createdTime'; fi
  TAB=$(printf '\t')
  sd_out=$(while IFS= read -r record || [ -n "$record" ]; do
    [ -n "$record" ] || continue
    sd_id=$(json_text id "$record")
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/acl_dropped/$sd_id" ]; then continue; fi
    printf '%s\t%s\t%s' "$sd_id" "$(json_text name "$record")" "$(json_text createdTime "$record")"
    grep "^$sd_id$TAB" "$(drive_acls_file)" | cut -f 2 | while IFS= read -r perm; do
      printf '\t%s|%s|%s' "$(json_opt emailAddress "$perm")" "$(json_opt role "$perm")" "$(json_opt type "$perm")"
    done
    printf '\n'
  done < "$GAM_MOCK_FIXTURES/shared_drives.json" | sort -t "$TAB" -k2,2)
  if [ "$2" = "shareddriveorganizers" ]; then
    printf 'id,name,organizers,createdTime\n'
    printf '%s\n' "$sd_out" | while IFS= read -r line; do
      [ -n "$line" ] || continue
      orgs=$(printf '%s\n' "$line" | tr '\t' '\n' | tail -n +4 | awk -F'|' '$2 == "organizer" && $3 == "user" && $1 ~ /@example\.com$/ {print $1; exit}')
      gam_row "$(printf '%s' "$line" | cut -f1)" "$(printf '%s' "$line" | cut -f2)" "$orgs" "$(printf '%s' "$line" | cut -f3)"
    done
    [ -n "$sd_out" ] || exit 60
    exit 0
  fi
  sd_max=$(printf '%s\n' "$sd_out" | awk -F'\t' '{ if (NF - 3 > m) m = NF - 3 } END { print m + 0 }')
  # `permissions` (the list's length) is a title only once WriteRowTitles writes a flattened row: with no drive row, GAM writes
  # the four it started with (review of #197; GamGUI's mock adds it always).
  sd_titles="User,id,name,createdTime"; k=0
  [ "$sd_max" -gt 0 ] && sd_titles="$sd_titles,permissions"
  while [ "$k" -lt "$sd_max" ]; do sd_titles="$sd_titles,permissions.$k.emailAddress,permissions.$k.role,permissions.$k.type"; k=$((k + 1)); done
  printf '%s\n' "$sd_titles"
  printf '%s\n' "$sd_out" | while IFS= read -r line; do
    [ -n "$line" ] || continue
    [ "$(printf '%s' "$line" | awk -F'\t' '{ print NF }')" -gt 3 ] || continue     # no permission: left out
    US=$(printf '\037')    # a separator that isn't whitespace to IFS, so an empty cell stays a cell
    cells=$(printf '%s' "$line" | awk -F'\t' -v m="$sd_max" -v us="$US" '{ out = ""; for (i = 4; i < 4 + m; i++) { split($i, p, "|"); out = out us p[1] us p[2] us p[3] } print substr(out, 2) }')
    set -- "$(drives_admin)" "$(printf '%s' "$line" | cut -f1)" "$(printf '%s' "$line" | cut -f2)" "$(printf '%s' "$line" | cut -f3)" \
      "$(printf '%s' "$line" | awk -F'\t' '{ print NF - 3 }')"
    old_ifs=$IFS; IFS=$US
    # shellcheck disable=SC2086
    for c in $cells; do set -- "$@" "$c"; done
    IFS=$old_ifs
    gam_row "$@"
  done
  printf '%s\n' "$sd_out" | awk -F'\t' 'NF > 3 { found = 1 } END { exit !found }' || exit 60
  exit 0
fi
# `gam print alerts` (doPrintShowAlerts at the 7.52.04 tag; a named report run on Reports, plan F7a, GamGUI #178): the Alert
# Center through the service account as the admin. Titles alertId,createTime always, then (sort titles) startTime,endTime,
# customerId,type,source,deleted and the flattened rest; none the two titles alone, exit 0 (60 never set).
# GAM_MOCK_STATE/denied/alerts is the service refused: 7.56.00 throws only badRequest/invalidArgument, so a 403 reaches
# callGAPI's systemErrorExit, "ERROR: 403: permissionDenied - <message>", HTTP_ERROR_RC 9, and no CSV (7.53.01 caught it as
# "Alerts Service/App not enabled", 73). GAM_MOCK_STATE/alerts_token_silent is a token Google refuses with one of
# REFRESH_PERM_ERRORS: handleOAuthTokenError returns None without a word and buildGAPIAlertCenterServiceObject exits with the
# unset rc, so nothing at all is written, exit 0. flattenJSON(alert, timeObjects=ALERT_TIME_OBJECTS) also writes updateTime and metadata.* raw (not time objects; etag
# is dropped at every level), and they move with any edit to an alert: GAM_MOCK_STATE/alerts_edited moves both times alone;
# GAM_MOCK_STATE/alerts_closed is the first alert closed (its status changed, and both times with it).
if [ "${1:-}" = "print" ] && [ "${2:-}" = "alerts" ]; then
  [ $# -eq 2 ] || not_modelled "print alerts with options"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/alerts_token_silent" ]; then exit 0; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/alerts" ]; then
    printf '\nERROR: 403: permissionDenied - The caller does not have permission\n' 1>&2; exit 9
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/no_alerts" ]; then echo "alertId,createTime"; exit 0; fi
  upd1="2026-11-18T07:12:05.120Z"; upd2="2026-11-20T15:40:03.004Z"; st1="NOT_STARTED"
  if [ -n "${GAM_MOCK_STATE:-}" ] && { [ -e "$GAM_MOCK_STATE/alerts_edited" ] || [ -e "$GAM_MOCK_STATE/alerts_closed" ]; }; then
    upd1="2026-11-23T09:01:44.871Z"; upd2="2026-11-23T09:02:10.302Z"
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/alerts_closed" ]; then st1="CLOSED"; fi
  echo "alertId,createTime,startTime,endTime,customerId,type,source,deleted,data.@type,data.email,metadata.alertId,metadata.customerId,metadata.severity,metadata.status,metadata.updateTime,updateTime"
  gam_row "a1b2c3d4-0001" "2026-11-18T07:12:00Z" "2026-11-18T07:10:00Z" "2026-11-18T07:10:00Z" "C03az79cb" \
    "Suspicious login" "Google identity" "False" "type.googleapis.com/google.apps.alertcenter.type.AccountWarning" "bob@example.com" \
    "a1b2c3d4-0001" "C03az79cb" "HIGH" "$st1" "$upd1" "$upd1"
  gam_row "a1b2c3d4-0002" "2026-11-20T15:40:00Z" "2026-11-20T15:38:00Z" "2026-11-20T15:38:00Z" "C03az79cb" \
    "User reported phishing" "Gmail phishing" "False" "type.googleapis.com/google.apps.alertcenter.type.MailPhishing" "" \
    "a1b2c3d4-0002" "C03az79cb" "MEDIUM" "NOT_STARTED" "$upd2" "$upd2"
  exit 0
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "shareddrives" ]; then
  [ "$*" = "print shareddrives noorgunits formatjson" ] || not_modelled "print shareddrives other than noorgunits formatjson"
  drives_refused 'User,id,name,JSON'
  printf 'User,id,name,JSON\n'
  while IFS= read -r record || [ -n "$record" ]; do
    [ -n "$record" ] || continue
    gam_row "$(drives_admin)" "$(json_text id "$record")" "$(json_text name "$record")" "$record"
  done < "$GAM_MOCK_FIXTURES/shared_drives.json"
  exit 0
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "shareddriveacls" ]; then
  [ "$*" = "print shareddriveacls oneitemperrow shownopermissionsdrives true formatjson" ] \
    || not_modelled "print shareddriveacls other than oneitemperrow shownopermissionsdrives true formatjson"
  drives_refused 'User,id,name,createdTime,JSON'
  printf 'User,id,name,createdTime,JSON\n'
  TAB=$(printf '\t')
  sd_wrote=""
  while IFS= read -r record || [ -n "$record" ]; do
    [ -n "$record" ] || continue
    sd_id=$(json_text id "$record"); sd_name=$(json_text name "$record"); sd_made=$(json_text createdTime "$record")
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/acl_dropped/$sd_id" ]; then continue; fi
    sd_wrote=1
    if ! grep -q "^$sd_id$TAB" "$(drive_acls_file)"; then
      gam_row "$(drives_admin)" "$sd_id" "$sd_name" "$sd_made" '{}'   # shownopermissionsdrives true: the drive, no permission
      continue
    fi
    grep "^$sd_id$TAB" "$(drive_acls_file)" | cut -f 2 | while IFS= read -r perm; do
      gam_row "$(drives_admin)" "$sd_id" "$sd_name" "$sd_made" "{\"permission\": $perm}"
    done
  done < "$GAM_MOCK_FIXTURES/shared_drives.json"
  [ -n "$sd_wrote" ] || exit 60      # every drive dropped: matchFeed empty, NO_ENTITIES_FOUND_RC, as for none
  exit 0
fi

# ---- Calendars (docs/domains/calendars.md; read from the vendored 7.48.22 build, not a tenant) --------------
# One data set: each directory user's calendar list (mock_gam/user_calendars/<user>.json), each calendar's
# rules (mock_gam/calendar_acls/<calendar>.json) and the rooms (mock_gam/resources.json), every record in the
# form GAM prints it. MockCalendarsTests.theCalendarsAgreeWithOneAnother holds them together. With
# GAM_MOCK_STATE, a calendar whose rules a write changed is read from $GAM_MOCK_STATE/acls/<calendar>, and a
# GAM_MOCK_STATE/nocalendar/<user> marker is a person with Calendar off.
# GAM's printGettingEntityItemForWhom, on stderr before a per-entity print (show_gettings is on by default):
# "Getting <items> for <whom>". GamError reads it as an unknown line; the app's reads drop it (GettingLines).
getting() { printf 'Getting %s for %s\n' "$1" "$2" 1>&2; }
calendar_off() { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nocalendar/$1" ]; }
# userCalServiceNotEnabledWarning (notACalendarUser): SERVICE_NOT_APPLICABLE_RC.
calendar_service_off() { printf 'User: %s, Calendar Service/App not enabled\n' "$1" 1>&2; exit 73; }
calendar_key() {  # <calendar id>: as the files name it (Google compares ids case-insensitively); a list or path isn't one
  case "$1" in *,*|*/*|"") not_modelled "a calendar id like $1" ;; esac
  lower "$1"
}
# A calendar `remove calendars` deleted while the mock keeps state: gone for every read and write after.
calendar_removed() { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/calendars_removed/$1" ]; }
acl_file() {  # <calendar key>: the file holding its rules, or nothing when there is no such calendar
  if calendar_removed "$1"; then return 0
  elif [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/acls/$1" ]; then printf '%s' "$GAM_MOCK_STATE/acls/$1"
  elif [ -f "$GAM_MOCK_FIXTURES/calendar_acls/$1.json" ]; then printf '%s' "$GAM_MOCK_FIXTURES/calendar_acls/$1.json"; fi
}
# A secondary calendar's owner: the user whose `user_owned_calendars` file lists it, or whoever it was handed to
# while the mock keeps state; nothing for a calendar the fixtures don't hold.
calendar_owner() {  # <calendar id>
  key=$(lower "$1")
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/calendar_owner/$key" ]; then cat "$GAM_MOCK_STATE/calendar_owner/$key"; return; fi
  file=$(grep -ilF "\"id\": \"$key\"" "$GAM_MOCK_FIXTURES"/user_owned_calendars/*.json 2>/dev/null | head -n 1)
  [ -n "$file" ] || return 0
  file=${file##*/}; file=${file%.json}; printf '%s' "${file%.hidden}"
}

rows_of() {  # <file> <key value>...: each record in the file after the key columns, as GAM's formatjson row
  rows_file=$1; shift
  while IFS= read -r record; do gam_row "$@" "$record"; done < "$rows_file"
}
# _printShowCalendarACLs (:41833-41902): the rules, or the header alone and NO_ENTITIES_FOUND_RC (60) for none.
print_acl_rows() {  # <file> <key value>...
  [ -s "$1" ] || exit 60
  rows_of "$@"
}

# `gam user <u> print calendars fields id,summary,accessrole,primary formatjson` (printShowCalendars, :55691-55840)
# -> primaryEmail,calendarId,JSON, the person's own calendar list. Each field must be a <CalendarListField>
# (grammar 6270-6287), matched lowercased as GAM matches it; only the four the app asks for are modelled, and
# GAM's other options are refused rather than answered in a guessed shape. GAM acts as the person: one who
# isn't a user fails before anything prints, and one with Calendar off fails after the "Getting" line, exit 73.
# `... ownedsecondary [showhidden] fields id,summary formatjson`: the calendars on that list the person is
# dataOwner of, `dataOwner` added to the fields (:55747-55748, :55771-55776). The grammar (6300) shows the two
# as alternatives, but they're one parser loop. calendarList.list leaves hidden entries out unless showHidden:
# `user_owned_calendars/<u>.json` are the visible ones, `<u>.hidden.json` the hidden ones.
CALENDAR_LIST_FIELDS="accessrole|backgroundcolor|colorid|conferenceproperties|defaultreminders|deleted|description|foregroundcolor|hidden|id|location|notificationsettings|primary|selected|summary|summaryoverride|timezone"
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "calendars" ]; then
  user=$(lower "$2"); shift 4; fj=""; want=" "; owned=""; hidden=""
  while [ $# -gt 0 ]; do
    case "$1" in
      fields)
        need_value $# "CalendarListFieldList"
        [ -n "$2" ] || empty_arg "CalendarListFieldList"
        set -f
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          field=$(printf '%s' "$field" | tr '[:upper:]' '[:lower:]' | tr -d '_')
          case "|$CALENDAR_LIST_FIELDS|" in *"|$field|"*) ;; *) invalid_choice "$field" "$CALENDAR_LIST_FIELDS" ;; esac
          case "$field" in id|summary|accessrole|primary) want="$want$field " ;; *) not_modelled "print calendars field $field" ;; esac
        done
        set +f
        shift 2 ;;
      formatjson) fj=1; shift ;;
      ownedsecondary) owned=1; shift ;;
      showhidden) hidden=1; shift ;;
      quotechar|delimiter|permissions|oneitemperrow|primary|noprimary|nogroups|noresources|nosystem|nousers|\
      addcsvdata|minaccessrole|showdeleted|showownorganizationonly|allcalendars)
        not_modelled "print calendars with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print calendars without formatjson"
  if [ -n "$owned" ]; then
    [ "$want" = " id summary " ] || not_modelled "print calendars ownedsecondary with fields$want"
    known_user "$user" || not_a_user "$user" Print
    # validateCalendar: a refused token GAM drops without a word (REFRESH_PERM_ERRORS), `if not cal: continue`: no "Getting" line, the
    # titles alone, exit 0.
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/quiet/$user" ]; then echo "primaryEmail,calendarId,JSON"; exit 0; fi
    getting Calendars "$user"
    if calendar_off "$user"; then calendar_service_off "$user"; fi
    echo "primaryEmail,calendarId,JSON"
    for file in "$GAM_MOCK_FIXTURES/user_owned_calendars/$user.json" ${hidden:+"$GAM_MOCK_FIXTURES/user_owned_calendars/$user.hidden.json"}; do
      [ -f "$file" ] || continue
      while IFS= read -r record; do
        id=$(json_text id "$record")
        [ "$(calendar_owner "$id")" = "$user" ] || continue   # handed over since (`calendars … transfer ownership`)
        gam_row "$user" "$id" "$record"
      done < "$file"
    done
    exit 0
  fi
  [ -z "$hidden" ] || not_modelled "print calendars with showhidden"
  for field in id summary accessrole primary; do
    case "$want" in *" $field "*) ;; *) not_modelled "print calendars without field $field" ;; esac
  done
  known_user "$user" || not_a_user "$user" Print
  getting Calendars "$user"
  if calendar_off "$user"; then calendar_service_off "$user"; fi
  echo "primaryEmail,calendarId,JSON"
  if [ -f "$GAM_MOCK_FIXTURES/user_calendars/$user.json" ]; then
    while IFS= read -r record; do
      id=$(json_text id "$record")
      calendar_removed "$(lower "$id")" && continue   # deleted since (`remove calendars`)
      gam_row "$user" "$id" "$record"
    done < "$GAM_MOCK_FIXTURES/user_calendars/$user.json"
  else   # an account `create user` made: its primary calendar only
    gam_row "$user" "$user" "{\"accessRole\": \"owner\", \"id\": \"$user\", \"primary\": true, \"summary\": \"$user\"}"
  fi
  exit 0
fi

# `gam user <u> print calendaracls primary formatjson` (printShowCalendarACLs, :55972) -> primaryEmail,calendarId,JSON,
# `primary` read as the person (:55338-55339), each rule's id, role and scope only (:41839). GAM checks the
# primary calendar before it says it's getting the rules, so Calendar off fails without the "Getting" line.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "calendaracls" ]; then
  [ $# -ge 5 ] || missing_arg "UserCalendarEntity"
  [ "$5" = "primary" ] || not_modelled "print calendaracls of a calendar but primary"
  user=$(lower "$2"); shift 5; fj=""
  while [ $# -gt 0 ]; do
    case "$1" in
      formatjson) fj=1; shift ;;
      quotechar|noselfowner|addcsvdata) not_modelled "print calendaracls with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print calendaracls without formatjson"
  known_user "$user" || not_a_user "$user" Print
  if calendar_off "$user"; then calendar_service_off "$user"; fi
  file=$(acl_file "$user")
  [ -n "$file" ] || not_modelled "the calendar rules of $user"
  getting "Calendar ACLs" "$user"
  echo "primaryEmail,calendarId,JSON"
  print_acl_rows "$file" "$user" "$user"
  exit 0
fi

# `gam calendars <list> transfer ownership <user>` (doCalendarsTransferOwnership, :55992-56014; GamUpdate 7.46.04;
# the grammar's 1690 lacks `ownership`, which getChoice requires: anything else is an invalid choice). Each calendar
# in the comma list in turn, "(i/n)" after each line when there's more than one: validateCalendar gets it with the
# admin's own access first, so one the admin can't see (here: one the fixtures don't hold) fails "Not Found" before
# any transfer; then transferOwnership as the admin: "Calendar: <id>, Ownership Transferred to: <user>" on stdout.
# A failure leaves the rest done, ACTION_FAILED_RC (50) at the end. (The new owner's refusal wording is
# approximate: the API's reason.)
if [ "${1:-}" = "calendars" ] && [ "${3:-}" = "transfer" ]; then
  [ $# -ge 4 ] || missing_arg "ownership"
  [ "$4" = "ownership" ] || invalid_choice "$4" "ownership"
  [ $# -ge 5 ] || missing_arg "EmailAddress"
  [ $# -eq 5 ] || invalid_arg "$6"
  to=$(lower "$5"); failed=""
  set -f; ids=$(printf '%s' "$2" | tr ',' ' '); set +f
  n=$(printf '%s\n' $ids | grep -c . || true); i=0
  for id in $ids; do
    i=$((i + 1)); of=""; [ "$n" -gt 1 ] && of=" ($i/$n)"
    owner=$(calendar_owner "$id")
    # `$GAM_MOCK_STATE/adminhidden/<id>`: a calendar the admin can't see, which validateCalendar's get can't find.
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/adminhidden/$(lower "$id")" ]; then owner=""; fi
    if [ -z "$owner" ]; then
      printf 'Calendar: %s, Transfer Ownership Failed: Not Found%s\n' "$id" "$of" 1>&2; failed=1; continue
    fi
    if ! known_user "$to"; then
      printf 'Calendar: %s, Transfer Ownership to: %s, Transfer Ownership Failed: Invalid Value%s\n' "$id" "$to" "$of" 1>&2
      failed=1; continue
    fi
    if [ -n "${GAM_MOCK_STATE:-}" ]; then
      mkdir -p "$GAM_MOCK_STATE/calendar_owner"; printf '%s' "$to" > "$GAM_MOCK_STATE/calendar_owner/$(lower "$id")"
    fi
    printf 'Calendar: %s, Ownership Transferred to: %s%s\n' "$id" "$to" "$of"
  done
  [ -z "$failed" ] || exit 50
  exit 0
fi

# `gam calendars <id> print acls|calendaracls formatjson` (doCalendarsPrintShowACLs, :41940) -> calendarId,JSON.
# GAM acts as the admin for an id ending .calendar.google.com, and as the address otherwise (validateCalendar,
# :41572-41589); a calendar it can't get fails "Calendar: <id>, Print Failed: Not Found", ACTION_FAILED_RC
# (50), before the "Getting" line. (Approximate: whether the admin can read a secondary calendar it isn't on,
# plan Q2; the mock answers for every calendar it holds.)
if [ "${1:-}" = "calendars" ] && [ "${3:-}" = "print" ] && { [ "${4:-}" = "calendaracls" ] || [ "${4:-}" = "acls" ]; }; then
  cal="$2"; key=$(calendar_key "$2"); shift 4; fj=""
  while [ $# -gt 0 ]; do
    case "$1" in
      formatjson) fj=1; shift ;;
      quotechar|noselfowner|addcsvdata) not_modelled "print calendaracls with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print calendaracls without formatjson"
  file=$(acl_file "$key")
  if [ -z "$file" ]; then printf 'Calendar: %s, Print Failed: Not Found\n' "$cal" 1>&2; exit 50; fi
  getting "Calendar ACLs" "$cal"
  echo "calendarId,JSON"
  print_acl_rows "$file" "$cal"
  exit 0
fi

# `gam calendars <id> print settings fields id,dataowner formatjson` (doCalendarsPrintShowSettings, :43687-43730 at 7.51.00,
# unchanged at 7.52.01) -> calendarId,JSON: `calendars.get` as the admin (validateCalendar, as above), the JSON keys sorted.
# `dataowner` is in CALENDAR_SETTINGS_FIELDS_CHOICE_MAP (:43669-43678), which the grammar's <CalendarSettingsField> leaves
# out; `id` is always fetched (initialField). Google's Calendars resource: `dataOwner` "The email of the owner of the
# calendar. Set only for secondary calendars. Read-only." Here a secondary calendar's data owner is calendar_owner (the
# `user_owned_calendars` file that lists it, or whoever it was handed to), and a calendar with none has no `dataOwner`. A
# calendar GAM can't get is validateCalendar's "Calendar: <id>, Print Failed: Not Found", exit 50, then the titles alone
# (the file is written at the end). Only the app's fields are modelled.
if [ "${1:-}" = "calendars" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "settings" ]; then
  cal="$2"; key=$(calendar_key "$2"); shift 4; fj=""; fields=""
  while [ $# -gt 0 ]; do
    case "$1" in
      fields) need_value $# "CalendarSettingsFieldList"; fields=$(lower "$2"); shift 2 ;;
      formatjson) fj=1; shift ;;
      todrive|quotechar|autoacceptinvitations|conferenceproperties|dataowner|description|id|location|summary|timezone)
        not_modelled "print settings with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print settings without formatjson"
  [ "$fields" = "id,dataowner" ] || not_modelled "print settings with fields ${fields:-(none)}: the app asks for id,dataowner"
  if [ -z "$(acl_file "$key")" ]; then
    printf 'Calendar: %s, Print Failed: Not Found\n' "$cal" 1>&2; echo "calendarId,JSON"; exit 50
  fi
  owner=""
  case "$key" in *@group.calendar.google.com) owner=$(calendar_owner "$key") ;; esac
  echo "calendarId,JSON"
  if [ -n "$owner" ]; then
    gam_row "$cal" "{\"dataOwner\": \"$owner\", \"id\": \"$key\"}"
  else
    gam_row "$cal" "{\"id\": \"$key\"}"
  fi
  exit 0
fi

# `gam print resources fields id,name,email,resourcetype,buildingid formatjson` (doPrintShowResourceCalendars,
# :41423-41548) -> resourceId,resourceName,JSON; buildingId as `id:<id>` beside a looked-up buildingName, which
# is the raw id for a building GAM can't name (:41515-41517, :40799-40802). Each field must be a
# <ResourceFieldName> (grammar 4887-4910); only the five the app asks for are modelled. GAM's `query` is a
# structured filter GamGUI never sends (it filters the list itself), so it is refused, as is every other option.
RESOURCE_FIELDS="acls|autoacceptinvitations|buildingid|calendar|capacity|category|description|email|featureinstances|features|floor|floorsection|generatedresourcename|id|name|resourcecategory|resourcedescription|resourceemail|resourceid|resourcename|resourcetype|type|uservisibledescription"
if [ "${1:-}" = "print" ] && [ "${2:-}" = "resources" ]; then
  shift 2; fj=""; want=" "
  while [ $# -gt 0 ]; do
    case "$1" in
      fields)
        need_value $# "ResourceFieldNameList"
        [ -n "$2" ] || empty_arg "ResourceFieldNameList"
        set -f
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          field=$(printf '%s' "$field" | tr '[:upper:]' '[:lower:]' | tr -d '_')
          case "|$RESOURCE_FIELDS|" in *"|$field|"*) ;; *) invalid_choice "$field" "$RESOURCE_FIELDS" ;; esac
          case "$field" in id|name|email|resourcetype|buildingid) want="$want$field " ;; *) not_modelled "print resources field $field" ;; esac
        done
        set +f
        shift 2 ;;
      formatjson) fj=1; shift ;;
      query|allfields|acls|noselfowner|calendar|convertcrnl|quotechar|showitemcountonly) not_modelled "print resources with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print resources without formatjson"
  for field in id name email resourcetype buildingid; do
    case "$want" in *" $field "*) ;; *) not_modelled "print resources without field $field" ;; esac
  done
  echo "resourceId,resourceName,JSON"
  while IFS= read -r record; do
    gam_row "$(json_text resourceId "$record")" "$(json_text resourceName "$record")" "$record"
  done < "$GAM_MOCK_FIXTURES/resources.json"
  exit 0
fi

# Ported from GamGUI's mock (#185, #187).
# One shared drive's members (roadmap 4.7): the top-level drivefileacl commands as the 7.52.05 tag runs them, the admin with
# domain admin access on the drive itself (doPrintShowDriveFileACLs, doCreateDriveFileACL, doUpdateDriveFileACLs,
# doDeleteDriveFileACLs). Only the shapes the app sends: `shareddriveid <id>`, a member as `id:<permission ID>`, formatjson.
# The read writes one row per drive it read, `Owner,id,JSON`, JSON {"permissions": [...]} even with none. Google not knowing
# the drive (notFound) or refusing it (GAM_MOCK_STATE/acl_dropped/<id>: forbidden) is entityActionFailedWarning, exit 50,
# the titles alone. GAM_MOCK_STATE/drive_token_silent skips the admin without a word (_validateUserGetFileIDs gets no
# service): the read writes its titles alone and a write writes nothing, both exit 0. A write that ran says "Drive
# File/Folder ID: <drive>, Permission ID: <id>, <Created|Updated|Deleted>" on stdout (entityActionPerformed). Google's own
# refusals: a role of owner (ownerOnTeamDriveItemNotSupported), an outside address on a drive limited to the domain's users
# (teamDriveDomainUsersOnlyRestriction), each exit 50; an update or a delete of a permission the drive doesn't hold is
# entityDoesNotHaveItemWarning, exit 56. Under GAM_MOCK_STATE a write changes drive_acls.tsv there, which every read uses.
drive_known() { grep -q "\"id\": \"$1\"" "$GAM_MOCK_FIXTURES/shared_drives.json"; }
drive_silent() { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/drive_token_silent" ]; }
drive_acls_copy() {  # the permissions a write may change: GAM_MOCK_STATE's copy (without a state dir, nothing is kept)
  [ -n "${GAM_MOCK_STATE:-}" ] || return 1
  [ -e "$GAM_MOCK_STATE/drive_acls.tsv" ] || cp "$GAM_MOCK_FIXTURES/shared_drive_acls.tsv" "$GAM_MOCK_STATE/drive_acls.tsv"
}
drive_role() {  # <GAM's word>: Drive's role (DRIVEFILE_ACL_ROLES_MAP), nothing for a word getChoice refuses
  case "$(lower "$1")" in
    commenter) echo commenter ;; contentmanager|fileorganizer|fileorganiser) echo fileOrganizer ;;
    contributor|editor|writer) echo writer ;; manager|organizer|organiser) echo organizer ;; owner) echo owner ;;
    read|reader|viewer) echo reader ;;
  esac
}
DRIVE_ROLE_WORDS='commenter|contentmanager|contributor|editor|fileorganizer|fileorganiser|manager|organizer|organiser|owner|read|reader|viewer|writer'
drive_acl_member() {  # <drive> <permission ID>: whether the drive holds it
  awk -F '\t' -v d="$1" -v p="\"id\": \"$2\"" '$1 == d && index($2, p) { found = 1 } END { exit !found }' "$(drive_acls_file)"
}
drive_acl_unknown() {  # <verb> <drive>: Google doesn't know the drive
  printf '  User: %s, Shared Drive: %s, %s Failed: Shared drive not found: %s\n' "$(drives_admin)" "$2" "$1" "$2" 1>&2
  exit 50
}
if [ "${1:-}" = "print" ] && [ "${2:-}" = "drivefileacls" ]; then
  { [ $# -eq 5 ] && [ "$3" = shareddriveid ] && [ "$5" = formatjson ]; } \
    || not_modelled "print drivefileacls other than shareddriveid <id> formatjson"
  sd_id=$4
  if drive_silent; then printf 'Owner,id,JSON\n'; exit 0; fi
  if ! drive_known "$sd_id"; then
    printf 'User: %s, Shared Drive: %s, Print Failed: Shared drive not found: %s\n' "$(drives_admin)" "$sd_id" "$sd_id" 1>&2
    printf 'Owner,id,JSON\n'; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/acl_dropped/$sd_id" ]; then
    printf 'User: %s, Drive File/Folder ID: %s, Print Failed: The user does not have sufficient permissions for this file.\n' \
      "$(drives_admin)" "$sd_id" 1>&2
    printf 'Owner,id,JSON\n'; exit 50
  fi
  TAB=$(printf '\t')
  perms=$(grep "^$sd_id$TAB" "$(drive_acls_file)" | cut -f 2 | paste -sd ',' -)
  printf 'Owner,id,JSON\n'
  gam_row "$(drives_admin)" "$sd_id" "{\"permissions\": [$perms]}"
  exit 0
fi
if { [ "${1:-}" = "create" ] || [ "${1:-}" = "add" ]; } && [ "${2:-}" = "drivefileacl" ]; then
  { [ $# -eq 8 ] && [ "$3" = shareddriveid ] && [ "$7" = role ]; } \
    || not_modelled "create drivefileacl other than shareddriveid <id> user|group <address> role <role>"
  sd_id=$4; kind=$(lower "$5"); who=$(lower "$6")
  case "$kind" in
    user|group) ;;
    anyone|domain) not_modelled "create drivefileacl $kind" ;;
    *) usage_error "Invalid choice ($5): Expected <anyone|domain|group|user>" ;;
  esac
  role=$(drive_role "$8"); [ -n "$role" ] || usage_error "Invalid choice ($8): Expected <$DRIVE_ROLE_WORDS>"
  if drive_silent; then exit 0; fi
  if [ "$1" = create ]; then verb=Create; done_word=Created; else verb=Add; done_word=Added; fi
  printf 'User: %s, %s 1 Drive File/Folder ACL\n' "$(drives_admin)" "$verb"
  drive_known "$sd_id" || drive_acl_unknown "$verb" "$sd_id"
  failed() { printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, %s Failed: %s\n' "$(drives_admin)" "$sd_id" "$who" "$verb" "$1" 1>&2; exit 50; }
  [ "$role" != owner ] || failed "Owner role is not supported for items in shared drives."
  if grep "\"id\": \"$sd_id\"" "$GAM_MOCK_FIXTURES/shared_drives.json" | grep -q '"domainUsersOnly": true' \
     && [ "${who#*@}" != example.com ]; then
    failed "This shared drive only allows members from its own domain."
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/drive_acl_refused" ]; then failed "Bad Request"; fi
  if drive_acls_copy; then
    new_id="09$(wc -l < "$GAM_MOCK_STATE/drive_acls.tsv" | tr -d ' ')1"
    printf '%s\t{"deleted": false, "domain": "%s", "emailAddress": "%s", "id": "%s", "kind": "drive#permission", "role": "%s", "type": "%s"}\n' \
      "$sd_id" "${who#*@}" "$who" "$new_id" "$role" "$kind" >> "$GAM_MOCK_STATE/drive_acls.tsv"
  fi
  printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, %s\n' "$(drives_admin)" "$sd_id" "$who" "$done_word"
  exit 0
fi
if [ "${1:-}" = "update" ] && [ "${2:-}" = "drivefileacl" ]; then
  { [ $# -eq 7 ] && [ "$3" = shareddriveid ] && [ "$6" = role ]; } \
    || not_modelled "update drivefileacl other than shareddriveid <id> id:<permission ID> role <role>"
  sd_id=$4
  case "$5" in id:?*) pid=${5#id:} ;; *) not_modelled "a drive member named other than id:<permission ID>" ;; esac
  role=$(drive_role "$7"); [ -n "$role" ] || usage_error "Invalid choice ($7): Expected <$DRIVE_ROLE_WORDS>"
  if drive_silent; then exit 0; fi
  printf 'User: %s, Update 1 Drive File/Folder ACL\n' "$(drives_admin)"
  drive_known "$sd_id" || drive_acl_unknown Update "$sd_id"
  failed() { printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, Update Failed: %s\n' "$(drives_admin)" "$sd_id" "$pid" "$1" 1>&2; exit 50; }
  if ! drive_acl_member "$sd_id" "$pid"; then   # permissionNotFound: entityDoesNotHaveItemWarning, as for a delete
    printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, Does not exist\n' "$(drives_admin)" "$sd_id" "$pid" 1>&2
    exit 56
  fi
  [ "$role" != owner ] || failed "Owner role is not supported for items in shared drives."
  if drive_acls_copy; then
    awk -F '\t' -v OFS='\t' -v d="$sd_id" -v p="\"id\": \"$pid\"" -v r="$role" \
      '$1 == d && index($2, p) { gsub(/"role": "[A-Za-z]*"/, "\"role\": \"" r "\"", $2) } { print }' \
      "$GAM_MOCK_STATE/drive_acls.tsv" > "$GAM_MOCK_STATE/drive_acls.tmp" && mv "$GAM_MOCK_STATE/drive_acls.tmp" "$GAM_MOCK_STATE/drive_acls.tsv"
  fi
  printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, Updated\n' "$(drives_admin)" "$sd_id" "$pid"
  exit 0
fi
if [ "${1:-}" = "delete" ] && [ "${2:-}" = "drivefileacl" ]; then
  { [ $# -eq 5 ] && [ "$3" = shareddriveid ]; } || not_modelled "delete drivefileacl other than shareddriveid <id> id:<permission ID>"
  sd_id=$4
  case "$5" in id:?*) pid=${5#id:} ;; *) not_modelled "a drive member named other than id:<permission ID>" ;; esac
  if drive_silent; then exit 0; fi
  printf 'User: %s, Delete 1 Drive File/Folder ACL\n' "$(drives_admin)"
  drive_known "$sd_id" || drive_acl_unknown Delete "$sd_id"
  if ! drive_acl_member "$sd_id" "$pid"; then
    printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, Does not exist\n' "$(drives_admin)" "$sd_id" "$pid" 1>&2
    exit 56
  fi
  if drive_acls_copy; then
    awk -F '\t' -v d="$sd_id" -v p="\"id\": \"$pid\"" '!($1 == d && index($2, p))' \
      "$GAM_MOCK_STATE/drive_acls.tsv" > "$GAM_MOCK_STATE/drive_acls.tmp" && mv "$GAM_MOCK_STATE/drive_acls.tmp" "$GAM_MOCK_STATE/drive_acls.tsv"
  fi
  printf '  User: %s, Drive File/Folder ID: %s, Permission ID: %s, Deleted\n' "$(drives_admin)" "$sd_id" "$pid"
  exit 0
fi

# Ported from GamGUI's mock (#188).
# A folder of mixed ownership (roadmap 4.8): drive_folders.tsv holds, per folder, its owner and each item under it at any
# depth (a `-` item: the folder is empty). Under GAM_MOCK_STATE, folder_moved.tsv names the files a move took into a drive
# and folder_copied.tsv those a copy made there, so the count read after a move sees only what is left.
folder_items() {  # <folder>: the item records under it, minus those a move took
  TAB=$(printf '\t')
  grep "^$1$TAB" "$GAM_MOCK_FIXTURES/drive_folders.tsv" | cut -f 3 | grep -v '^-$' | while IFS= read -r record; do
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/folder_moved.tsv" ] \
      && grep -qx "$(json_text id "$record")" "$GAM_MOCK_STATE/folder_moved.tsv"; then continue; fi
    printf '%s\n' "$record"
  done
}
folder_owner() { grep "^$1$(printf '\t')" "$GAM_MOCK_FIXTURES/drive_folders.tsv" | head -n 1 | cut -f 2; }
item_owner() { printf '%s' "$1" | sed -n 's/.*"owners": \[{[^]]*"emailAddress": "\([^"]*\)".*/\1/p'; }
# `user <u> print filelist select id:<folder> showparent showownedby any excludetrashed fields id,name,mimeType,owners
# formatjson`, read as the folder's owner: the folder's own row first (showparent), then each item under it not in the trash.
# A folder Google doesn't show the person (not in the fixture, or someone else's) is notFound: entityActionFailedWarning sets
# 50, then printFileList's "no row" sets 60 over it (setSysExitRC is last-wins), so the titles alone and exit 60 — the same
# exit an empty folder would give without showparent. The titles with rows are approximate (Owner,id,name,JSON).
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "filelist" ] && [ "${5:-}" = "select" ] \
  && [ "${6#id:}" != "${6:-}" ]; then
  { [ $# -eq 13 ] && [ "$7" = showparent ] && [ "$8" = showownedby ] && [ "$9" = any ] && [ "${10}" = excludetrashed ] \
    && [ "${11}" = fields ] && [ "${13}" = formatjson ]; } \
    || not_modelled "print filelist select id:<folder> other than showparent showownedby any excludetrashed fields … formatjson"
  [ "${12}" = "id,name,mimeType,owners" ] || not_modelled "print filelist select id:<folder> with fields ${12}"
  user=$(lower "$2"); folder=${6#id:}
  if ! known_user "$user"; then
    printf 'User: %s, User Print Failed: invalid_grant: Invalid email or User ID\n' "$user" 1>&2
    echo "Owner,id,name,owners.emailAddress"; exit 60
  fi
  if [ "$(folder_owner "$folder")" != "$user" ]; then
    printf 'User: %s, Drive Folder/File: %s, Print Failed: Not Found\n' "$user" "$folder" 1>&2
    echo "Owner,id,name,owners.emailAddress"; exit 60
  fi
  echo "Owner,id,name,JSON"
  gam_row "$user" "$folder" "$folder" \
    "{\"id\": \"$folder\", \"mimeType\": \"application/vnd.google-apps.folder\", \"name\": \"$folder\", \"owners\": [{\"emailAddress\": \"$user\"}]}"
  folder_items "$folder" | while IFS= read -r record; do
    case "$record" in *'"trashed": true'*) continue ;; esac
    gam_row "$user" "$(json_text id "$record")" "$(json_text name "$record")" "$record"
  done
  exit 0
fi

# A folder into a shared drive (roadmap 4.8), moveDriveFile and copyDriveFile at the 7.52.05 tag, as the app sends them:
#   user <u> move drivefile id:<folder> teamdriveparentid <drive> retainsourcefolders duplicatefolders merge duplicatefiles skip
#   user <u> copy drivefile id:<folder> teamdriveparentid <drive> recursive copysubfilesownedby others duplicatefolders merge
#        duplicatefiles skip excludetrashed suppressnotselectedmessages
# A folder the person doesn't own (drive_folders.tsv) is fileNotFound: entityActionFailedWarning, exit 50. A drive Google
# doesn't know is the same. verifyorganizer (on by default) asks Drive for the person's own permission on the drive: anything
# but organizer is entityActionNotPerformedWarning "Role must be organizer", exit 51, and nothing moves. The move lists each
# folder's children trashed or not: a trashed one into a shared drive is NOT_MOVABLE_IN_TRASH (not performed, 51). Each other
# file is one Drive update: the person's own moves; another's in the domain moves only when its owner is a member of the
# drive (else fileOwnerNotMemberOfTeamDrive); one owned outside the domain (example.com here) Drive refuses
# (crossDomainMoveRestriction). A refusal is entityActionFailedWarning, 50, and the rest still move. The copy skips the trash
# (excludetrashed) and, silently (suppressnotselectedmessages), the person's own files; it copies each other file still in
# the folder, and one it already copied is a duplicate the `skip` leaves (not performed, 51). setSysExitRC is last-wins, so
# the exit is the last warning's. Line wording approximate. Under GAM_MOCK_STATE, folder_moved.tsv and folder_copied.tsv keep
# what each run did.
if [ "${1:-}" = "user" ] && { [ "${3:-}" = "move" ] || [ "${3:-}" = "copy" ]; } && [ "${4:-}" = "drivefile" ]; then
  verb=$3
  if [ "$verb" = move ]; then
    { [ $# -eq 12 ] && [ "${5#id:}" != "$5" ] && [ "$6" = teamdriveparentid ] && [ "$8" = retainsourcefolders ] \
      && [ "$9" = duplicatefolders ] && [ "${10}" = merge ] && [ "${11}" = duplicatefiles ] && [ "${12}" = skip ]; } \
      || not_modelled "move drivefile other than id:<folder> teamdriveparentid <drive> retainsourcefolders duplicatefolders merge duplicatefiles skip"
  else
    { [ $# -eq 16 ] && [ "${5#id:}" != "$5" ] && [ "$6" = teamdriveparentid ] && [ "$8" = recursive ] \
      && [ "$9" = copysubfilesownedby ] && [ "${10}" = others ] && [ "${11}" = duplicatefolders ] && [ "${12}" = merge ] \
      && [ "${13}" = duplicatefiles ] && [ "${14}" = skip ] && [ "${15}" = excludetrashed ] \
      && [ "${16}" = suppressnotselectedmessages ]; } \
      || not_modelled "copy drivefile other than id:<folder> teamdriveparentid <drive> recursive copysubfilesownedby others duplicatefolders merge duplicatefiles skip excludetrashed suppressnotselectedmessages"
  fi
  user=$(lower "$2"); folder=${5#id:}; sd_id=$7; TAB=$(printf '\t')
  Verb=$( [ "$verb" = move ] && echo Move || echo Copy )
  if ! known_user "$user"; then
    printf 'User: %s, Drive File/Folder ID: %s, %s Failed: invalid_grant: Invalid email or User ID\n' "$user" "$folder" "$Verb" 1>&2
    exit 50
  fi
  # The drive first, as GAM reads it (moveDriveFile and copyDriveFile call _getDriveFileParentInfo before any file, 7.53.01):
  # one Drive doesn't know is entityActionNotPerformedWarning, ACTION_NOT_PERFORMED_RC 51, "shareddriveparentid: <id>, <why>".
  # GAM takes any folder in a shared drive as the parent; only a drive's own ID is modelled (shared_drives.json).
  drive_known "$sd_id" || { printf 'User: %s, Drive File: , Not Performed: shareddriveparentid: %s, File not found: %s.\n' \
    "$user" "$sd_id" "$sd_id" 1>&2; exit 51; }
  if [ "$(folder_owner "$folder")" != "$user" ]; then
    printf 'User: %s, Drive File/Folder ID: %s, %s Failed: File not found: %s.\n' "$user" "$folder" "$Verb" "$folder" 1>&2
    exit 50
  fi
  role=$(grep "^$sd_id$TAB" "$(drive_acls_file)" | cut -f 2 | grep "\"emailAddress\": \"$user\"" \
    | sed -n 's/.*"role": "\([a-zA-Z]*\)", "type".*/\1/p' | head -n 1)
  if [ "$role" != organizer ]; then
    printf 'User: %s, Shared Drive ID: %s, Role: %s, Not Performed: Role must be organizer\n' "$user" "$sd_id" "${role:-Unknown}" 1>&2
    exit 51
  fi
  rc=0
  printf 'User: %s, %s 1 Drive File/Folder\n' "$user" "$Verb"
  items=$(folder_items "$folder")
  while IFS= read -r record; do
    [ -n "$record" ] || continue
    id=$(json_text id "$record"); name=$(json_text name "$record"); owner=$(lower "$(item_owner "$record")")
    case "$record" in *'"mimeType": "application/vnd.google-apps.folder"'*) continue ;; esac
    trashed=""; case "$record" in *'"trashed": true'*) trashed=1 ;; esac
    if [ "$verb" = move ]; then
      if [ -n "$trashed" ]; then
        printf '  User: %s, Drive File: %s(%s), Not Performed: Not movable, in trash\n' "$user" "$name" "$id" 1>&2
        rc=51; continue
      fi
      member=""
      grep "^$sd_id$TAB" "$(drive_acls_file)" | grep -q "\"emailAddress\": \"$owner\"" && member=1
      why=""
      case "$owner" in
        "$user") ;;
        *@example.com) [ -n "$member" ] || why="The file owner is not a member of the shared drive." ;;
        *) why="Moving files across domains is not allowed." ;;
      esac
      if [ -n "$why" ]; then
        printf '  User: %s, Drive File: %s(%s), Move Failed: %s\n' "$user" "$name" "$id" "$why" 1>&2
        rc=50; continue
      fi
      [ -n "${GAM_MOCK_STATE:-}" ] && printf '%s\n' "$id" >> "$GAM_MOCK_STATE/folder_moved.tsv"
      printf '  User: %s, Drive File: %s(%s), Moved To: Shared Drive ID: %s, Drive File: %s(%s)\n' \
        "$user" "$name" "$id" "$sd_id" "$name" "$id"
    else
      { [ -n "$trashed" ] || [ "$owner" = "$user" ]; } && continue
      if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/folder_copied.tsv" ] && grep -qx "$id" "$GAM_MOCK_STATE/folder_copied.tsv"; then
        printf '  User: %s, Drive File: %s, Drive File: %s, Not Performed: Duplicate\n' "$user" "$name" "$name" 1>&2
        rc=51; continue
      fi
      [ -n "${GAM_MOCK_STATE:-}" ] && printf '%s\n' "$id" >> "$GAM_MOCK_STATE/folder_copied.tsv"
      printf '  User: %s, Drive File: %s(%s), Copied To: Shared Drive ID: %s, Drive File: %s(c%s)\n' \
        "$user" "$name" "$id" "$sd_id" "$name" "$id"
    fi
  done <<EOF_ITEMS
$items
EOF_ITEMS
  [ "$verb" = move ] && printf '  User: %s, Drive Folder: (%s), Retained\n' "$user" "$folder"
  exit $rc
fi

# Ported from GamGUI's mock (#189).
# Create and rename a shared drive (roadmap 5.1), createSharedDrive and updateSharedDrive at the 7.52.05 tag, as the app
# sends them:
#   user <u> create shareddrive <Name>                 as that person, who becomes its Manager
#   update shareddrive shareddriveid <id> name <Name>  as the admin, useDomainAdminAccess
# The name is a getString with checkBlank: blank is a usage error (2). Create: an address that isn't a user fails at its
# token (50); GAM_MOCK_STATE/no_drive_create is the admin's policy (userCannotCreateTeamDrives, 50); a name another drive has
# is created anyway (Drive doesn't check). Rename: a drive Google doesn't have is entityActionFailedWarning (50). Under
# GAM_MOCK_STATE drives_created.tsv and drives_renamed.tsv keep what was done. Wording approximate.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "create" ] && [ "${4:-}" = "shareddrive" ]; then
  [ $# -eq 5 ] || not_modelled "create shareddrive with options"
  case "$5" in *[![:space:]]*) ;; *) usage_error "Blank argument: Expected <Name>" ;; esac
  known_user "$(lower "$2")" || not_a_user "$2" Create
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/no_drive_create" ]; then
    printf 'User: %s, Request ID: 6f1c0d2e-0000-4000-8000-000000000001, Create Failed: The user does not have sufficient permissions to create shared drives.\n' "$2" 1>&2
    exit 50
  fi
  n=1
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    n=$(( $(wc -l < "$GAM_MOCK_STATE/drives_created.tsv" 2>/dev/null || echo 0) + 1 ))
    printf '%s\t%s\n' "$(lower "$2")" "$5" >> "$GAM_MOCK_STATE/drives_created.tsv"
  fi
  printf 'User: %s, Shared Drive Name: %s, Shared Drive ID: 0ANEW%sUk9PVA, Created\n' "$(lower "$2")" "$5" "$n"
  exit 0
fi
if [ "${1:-}" = "update" ] && [ "${2:-}" = "shareddrive" ]; then
  { [ $# -eq 6 ] && [ "$3" = shareddriveid ] && [ "$5" = name ]; } || not_modelled "update shareddrive other than shareddriveid <id> name <name>"
  case "$6" in *[![:space:]]*) ;; *) usage_error "Blank argument: Expected <Name>" ;; esac
  if ! drive_known "$4"; then
    printf 'User: %s, Shared Drive ID: %s, Update Failed: Shared drive not found: %s\n' "$(drives_admin)" "$4" "$4" 1>&2
    exit 50
  fi
  [ -z "${GAM_MOCK_STATE:-}" ] || printf '%s\t%s\n' "$4" "$6" >> "$GAM_MOCK_STATE/drives_renamed.tsv"
  printf 'User: %s, Shared Drive Name: %s, Shared Drive ID: %s, Updated: name\n' "$(drives_admin)" "$6" "$4"
  exit 0
fi

# A shared drive's files (roadmap 4.7, the Builder's "List a shared drive's files"), read as a member: only `select
# shareddriveid <id> showownedby any fields <the app's fields> formatjson`. Data: shared_drive_files.tsv (drive id, a file).
# Someone not among the drive's members (shared_drive_acls.tsv, or GAM_MOCK_STATE's copy once a member change made one) gets
# Google's notFound, which printFileList passes to entityActionFailedWarning: "User: <u>, Shared Drive ID: <id>, Print
# Failed: …", exit 50. A drive with no file writes the no-data titles (Owner,id,name,owners.emailAddress with formatjson
# and fields) and exits 60, as printFileList does with no row. The titles with rows are approximate (Owner,id,name,JSON).
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "filelist" ] && [ "${5:-}" = "select" ]; then
  { [ $# -eq 12 ] && [ "$6" = shareddriveid ] && [ "$8" = showownedby ] && [ "$9" = any ] && [ "${10}" = fields ] \
    && [ "${12}" = formatjson ]; } || not_modelled "print filelist select other than shareddriveid <id> showownedby any fields … formatjson"
  [ "${11}" = "id,name,mimeType,modifiedTime,lastModifyingUser,webViewLink" ] \
    || not_modelled "print filelist select with fields ${11} (the fixture holds the app's; GAM fetches only those named)"
  user=$(lower "$2"); sd_id=$7; TAB=$(printf '\t')
  if ! known_user "$user"; then
    printf 'User: %s, User Print Failed: invalid_grant: Invalid email or User ID\n' "$user" 1>&2
    echo "Owner,id,name,owners.emailAddress"; exit 60
  fi
  acls="$GAM_MOCK_FIXTURES/shared_drive_acls.tsv"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/drive_acls.tsv" ]; then acls="$GAM_MOCK_STATE/drive_acls.tsv"; fi
  if ! grep "^$sd_id$TAB" "$acls" | grep -q "\"emailAddress\": \"$user\""; then
    printf 'User: %s, Shared Drive ID: %s, Print Failed: Shared drive not found: %s.\n' "$user" "$sd_id" "$sd_id" 1>&2
    echo "Owner,id,name,owners.emailAddress"; exit 50
  fi
  if ! grep -q "^$sd_id$TAB" "$GAM_MOCK_FIXTURES/shared_drive_files.tsv"; then echo "Owner,id,name,owners.emailAddress"; exit 60; fi
  echo "Owner,id,name,JSON"
  grep "^$sd_id$TAB" "$GAM_MOCK_FIXTURES/shared_drive_files.tsv" | cut -f 2 | while IFS= read -r record; do
    gam_row "$user" "$(json_text id "$record")" "$(json_text name "$record")" "$record"
  done
  exit 0
fi

# `<user> print filelist showmimetype gscript fields <DriveFieldNameList> formatjson` -> GAM's CSV, `Owner`, `id`, `name` and a
# `JSON` column per file (printFileList, gam/__init__.py:61056-61700 at 7.48.30; the compromised-account check's Apps Script
# projects): the projects in mock_gam/script_projects.tsv the user owns (an owner, a tab, the file as GAM's JSON prints it),
# exit 0. GAM puts the MIME type into Drive's query beside its default `'me' in owners`, so only the user's own files of that
# type, the bin's included (no excludetrashed). printFileList exits 60 whenever it printed no row (`if not csvPF.rows:
# setSysExitRC(NO_ENTITIES_FOUND_RC)`), overwriting each failure's own code: none is "Got 0 Drive Files/Folders … for <u>…"
# (written once files.list returned) and the titles alone; a refused token is its warning before any listing ("User: <u>, User
# Print Failed: …"); Drive off is GAM_MOCK_STATE/nodrive/<user>, the listing begun and then userDriveServiceNotEnabledWarning;
# GAM_MOCK_STATE/quiet/<user> a refresh error handleOAuthTokenError drops without a word (REFRESH_PERM_ERRORS); all 60. Only
# this form: that MIME type, the app's fields (GAM fetches only those named; any other isn't modelled), formatjson; any other
# option is refused as not modelled, and any other `print filelist` falls to the refusal below. Header order approximate.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "filelist" ] \
   && [ "$(printf '%s' "${5:-}" | tr '[:upper:]' '[:lower:]' | tr -d '_')" = showmimetype ]; then
  user=$2; shift 4; mime=""; fields=""; fj=""
  while [ $# -gt 0 ]; do
    word=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '_')
    case "$word" in
      showmimetype) need_value $# "MimeTypeList"; mime=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]'); shift 2 ;;
      fields) need_value $# "DriveFieldNameList"; fields=$2; shift 2 ;;
      formatjson) fj=1; shift ;;
      *) not_modelled "print filelist with $1" ;;
    esac
  done
  [ "$mime" = gscript ] || not_modelled "print filelist other than the Apps Script projects (showmimetype gscript)"
  [ -n "$fj" ] || not_modelled "print filelist without formatjson"
  for field in $(printf '%s' "$fields" | tr ',' ' '); do
    case "$field" in id|name|createdtime|modifiedtime|trashed|lastmodifyinguser) ;; *) not_modelled "print filelist field $field" ;; esac
  done
  for field in id name createdtime modifiedtime trashed lastmodifyinguser; do
    case ",$fields," in *",$field,"*) ;; *) not_modelled "print filelist without field $field (the fixture holds it; GAM fetches only the fields named)" ;; esac
  done
  none="Owner,id,name,owners.emailAddress,JSON"
  if ! known_user "$user"; then
    printf 'User: %s, User Print Failed: invalid_grant: Invalid email or User ID\n' "$user" 1>&2; echo "$none"; exit 60
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/quiet/$user" ]; then echo "$none"; exit 60; fi
  query="'me' in owners and (mimeType = 'application/vnd.google-apps.script')"
  printf 'Getting all Drive Files/Folders that match query (%s) for %s\n' "$query" "$user" 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nodrive/$user" ]; then
    printf 'User: %s, Drive Service/App not enabled\n' "$user" 1>&2; echo "$none"; exit 60
  fi
  owned=$(awk -F '\t' -v who="$user" '$1 == who { print substr($0, length($1) + 2) }' "$GAM_MOCK_FIXTURES/script_projects.tsv")
  n=$(printf '%s' "$owned" | grep -c . || true)
  if [ "$n" -eq 1 ]; then noun="Drive File/Folder"; else noun="Drive Files/Folders"; fi
  printf '\rGot %s %s that matched query (%s) for %s...\r\n' "$n" "$noun" "$query" "$user" 1>&2
  if [ "$n" -eq 0 ]; then echo "$none"; exit 60; fi
  echo "Owner,id,name,JSON"
  printf '%s\n' "$owned" | while IFS= read -r record; do
    gam_row "$user" "$(json_text id "$record")" "$(json_text name "$record")" "$record"
  done
  exit 0
fi

# ---- Events (docs/domains/calendars.md, "Events"; read from GAM 7.51.00's source, checked unchanged at 7.52.01) ----
# Each calendar's events: mock_gam/calendar_events/<calendar>.json, one record per line as GAM prints it in the JSON cell
# (cleanJSON, keys sorted). Ids are Google's base32hex (a-v, 0-9). With GAM_MOCK_STATE, an event deleted is listed in
# $GAM_MOCK_STATE/events_deleted/<calendar>, and a calendar removed in $GAM_MOCK_STATE/calendars_removed/<calendar>.
EVENT_FIELDS="anyonecanaddself|attachments|attendees|attendeesomitted|colorid|conferencedata|created|creator|description|end|endtime|endtimeunspecified|eventtype|extendedproperties|focustimeproperties|gadget|guestscaninviteothers|guestscanmodify|guestscanseeotherguests|hangoutlink|htmllink|icaluid|id|location|locked|organiser|organizer|originalstart|originalstarttime|outofofficeproperties|privatecopy|recurrence|recurringeventid|reminders|sequence|source|start|starttime|status|summary|transparency|updated|visibility|workinglocationproperties"
event_deleted() {  # <calendar key> <event id>
  [ -n "${GAM_MOCK_STATE:-}" ] && grep -qxF -- "$2" "$GAM_MOCK_STATE/events_deleted/$1" 2>/dev/null
}
events_file() {  # <calendar key>: its events, or /dev/null for a calendar the mock holds none for
  if [ -f "$GAM_MOCK_FIXTURES/calendar_events/$1.json" ]; then printf '%s' "$GAM_MOCK_FIXTURES/calendar_events/$1.json"
  else printf '/dev/null'; fi
}
event_has() {  # <calendar key> <event id>: an event the calendar holds, deleted or not
  grep -qF "\"id\": \"$2\"" "$(events_file "$1")"
}
event_time() {  # <json line> <start|end>: its date or dateTime as Google gives it
  printf '%s' "$1" | sed -n "s/.*\"$2\": {\"date[A-Za-z]*\": \"\([^\"]*\)\".*/\1/p"
}
# Seconds since the epoch of a time GAM passes on: `yyyy-mm-ddThh:mm:ss` with `Z` or an offset, or a bare `yyyy-mm-dd`, which
# getTimeOrDeltaFromNow (:2091-2116) makes midnight in GAM's `timezone` setting (`utc` unless set; the app sets none).
epoch() {  # <time>
  printf '%s\n' "$1" | awk '{
    s = $0; y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0; h = 0; mi = 0; sec = 0; off = 0
    if (length(s) > 10) {
      h = substr(s, 12, 2) + 0; mi = substr(s, 15, 2) + 0; sec = substr(s, 18, 2) + 0; z = substr(s, 20)
      if (z != "Z") off = (substr(z, 1, 1) == "-" ? -1 : 1) * (substr(z, 2, 2) * 3600 + substr(z, 5, 2) * 60)
    }
    yy = y - (m <= 2 ? 1 : 0); era = int(yy / 400); yoe = yy - era * 400
    doy = int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1
    days = era * 146097 + yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy - 719468
    printf "%d\n", days * 86400 + h * 3600 + mi * 60 + sec - off }'
}
# A real calendar day (yyyy-mm-dd): month 1-12, a day the month has, year 1 or later. GAM's strptime and arrow refuse
# 2026-02-30; macOS `date -j` would roll it to Mar 2, so this checks by arithmetic.
real_day() {  # <yyyy-mm-dd...>
  printf '%s\n' "$1" | awk '{ y = substr($0, 1, 4) + 0; m = substr($0, 6, 2) + 0; d = substr($0, 9, 2) + 0
    split("31 28 31 30 31 30 31 31 30 31 30 31", n, " ")
    if (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) n[2] = 29
    exit !(y >= 1 && m >= 1 && m <= 12 && d >= 1 && d <= n[m]) }'
}
need_time() {  # <Time> as getTimeOrDeltaFromNow reads it (:2093-2118 at 7.52.01): a yyyy-mm-dd day, or a full time with Z or an offset
  case "${1:-}" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
      real_day "$1" || usage_error "Invalid argument: Expected <yyyy-mm-dd>" ;;
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][+-][0-9][0-9]:[0-9][0-9] \
    | [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z)
      real_day "$1" || usage_error "Invalid argument: Expected <yyyy-mm-ddThh:mm:ss[.fff](Z|(+|-(hh:mm)))>" ;;
    "") missing_arg "yyyy-mm-ddThh:mm:ss[.fff](Z|(+|-(hh:mm)))" ;;
    *) not_modelled "an event time like $1" ;;
  esac
}

# `<calendars> <cal> print events [query <S>] [after <Time>] [before <Time>] [eventid <id>] fields <EventFieldNameList>
# formatjson` (doCalendarsPrintShowEvents, :43585; getCalendarEventEntity, :42159-42214; _printShowCalendarEvents,
# :43257-43302; _validateCalendarGetEvents, :42620-42694) -> calendarId,id,JSON. GAM writes "Getting Events for <cal>"
# first (printGettingEntityItemForWhom, :2731), acts as the admin for an id ending .calendar.google.com (validateCalendar,
# :41652-41669), and a calendar it can't get is "Calendar: <cal>, Print Failed: Not Found", exit 50. Each field must be in
# EVENT_FIELDS_CHOICE_MAP (:43310-43356; else an invalid choice, exit 2); GAM fetches only those, `id` first. `eventid`
# gets that one event (events.get): one Google never had is "Calendar: <cal>, Event: <id>, Print Failed: Not Found", exit
# 50; a deleted one is printed, `"status": "cancelled"`, exit 0 (Google's Events reference, `status`: "The get method always
# returns" cancelled events). Otherwise events.list with `q` (`query`), `timeMin` (`after`) and `timeMax` (`before`), which
# list leaves deleted events out; none found is the titles alone and NO_ENTITIES_FOUND_RC (60). The times compare instants
# as Google does (Events: list, `timeMin` "Lower bound (exclusive) for an event's end time", `timeMax` "Upper bound
# (exclusive) for an event's start time"): an event is kept when it ends after `after` and starts before `before`; a bare
# day is midnight UTC (GAM's `timezone`, see epoch). Approximate: Google's `q` searches more than the title (description,
# location, attendees), here a case-insensitive substring of the summary; an all-day event's date is midnight UTC, where
# Google reads it in the calendar's zone; and a series is compared by its first occurrence, where Google keeps one with any
# occurrence in range. The CSV is written at the end, so its titles come after any warning.
if [ "${1:-}" = "calendars" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "events" ]; then
  cal="$2"; key=$(calendar_key "$2"); shift 4; fj=""; only=""; query=""; after=""; before=""; fields=""
  while [ $# -gt 0 ]; do
    case "$1" in
      id|eventid) need_value $# "EventID"; only=$2; shift 2 ;;
      q|query|eventquery) need_value $# "Query"; [ -z "$query" ] || not_modelled "print events with two queries"; query=$2; shift 2 ;;
      after|starttime|timemin) need_value $# "Time"; need_time "$2"; after=$2; shift 2 ;;
      before|endtime|timemax) need_value $# "Time"; need_time "$2"; before=$2; shift 2 ;;
      fields)
        need_value $# "EventFieldNameList"
        [ -n "$2" ] || empty_arg "EventFieldNameList"
        set -f
        for field in $(printf '%s' "$2" | tr ',' ' '); do
          field=$(lower "$field")
          case "|$EVENT_FIELDS|" in *"|$field|"*) ;; *) invalid_choice "$field" "$EVENT_FIELDS" ;; esac
        done
        set +f
        fields=$(lower "$2"); shift 2 ;;
      formatjson) fj=1; shift ;;
      event|events|matchfield|maxinstances|includedeleted|includehidden|singleevents|showdeletedevents|orderby|timezone|\
      countsonly|showdayofweek|eventrowfilter|attendeeslist|addcsvdata|quotechar|todrive|updated|updatedmin|eventtype|eventtypes|\
      privateextendedproperty|sharedextendedproperty|showhiddeninvitations|alwaysincludeemail|icaluid|maxattendees)
        not_modelled "print events with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$fj" ] || not_modelled "print events without formatjson"
  [ "$fields" = "id,summary,start,end,recurrence,recurringeventid,organizer,creator,status" ] \
    || not_modelled "print events with fields ${fields:-(none)}: the data holds the app's"
  [ -z "$only" ] || [ -z "$query$after$before" ] || not_modelled "print events with an event id and a filter"
  # GamGUI's rule (`/calendars/events`): never every event. GAM would list them all; the app never asks, so it's refused.
  [ -n "$only$query$after$before" ] || not_modelled "print events with no query, days or event id (every event)"
  getting Events "$cal"
  if [ -z "$(acl_file "$key")" ] || calendar_removed "$key"; then
    printf 'Calendar: %s, Print Failed: Not Found\n' "$cal" 1>&2; echo "calendarId,id,JSON"; exit 50
  fi
  file=$(events_file "$key")
  if [ -n "$only" ] && ! event_has "$key" "$only"; then
    printf 'Calendar: %s, Event: %s, Print Failed: Not Found\n' "$cal" "$only" 1>&2
    echo "calendarId,id,JSON"; exit 50
  fi
  needle=$(lower "$query")
  [ -z "$after" ] || after=$(epoch "$after")
  [ -z "$before" ] || before=$(epoch "$before")
  rows=$(while IFS= read -r record; do
    id=$(json_text id "$record")
    if [ -n "$only" ]; then
      [ "$id" = "$only" ] || continue
      # events.get returns a deleted event, cancelled (its other fields as they were; keys stay sorted).
      if event_deleted "$key" "$id"; then record=$(printf '%s' "$record" | sed 's/"status": "[a-z]*"/"status": "cancelled"/'); fi
      gam_row "$cal" "$id" "$record"
      continue
    fi
    event_deleted "$key" "$id" && continue
    if [ -n "$needle" ]; then
      summary=$(printf '%s' "$record" | sed -n 's/.*"summary": "\(.*\)"}$/\1/p')
      case "$(lower "$summary")" in (*"$needle"*) ;; (*) continue ;; esac
    fi
    if [ -n "$after" ]; then [ "$(epoch "$(event_time "$record" end)")" -gt "$after" ] || continue; fi
    if [ -n "$before" ]; then [ "$(epoch "$(event_time "$record" start)")" -lt "$before" ] || continue; fi
    gam_row "$cal" "$id" "$record"
  done < "$file")
  echo "calendarId,id,JSON"
  [ -n "$rows" ] || exit 60
  printf '%s\n' "$rows"
  exit 0
fi

# Reads whose GAM shape this mock doesn't model, refused rather than answered in a guessed one: they printed
# NDJSON, which GAM never prints for them. No app screen reads them yet. Their CSV, read at 7.48.22, for
# whoever models one (in GAM's dialect, gam_row; the data from git history):
# - `user <u> print filelist … formatjson`: an `Owner` column, then Drive's own (printFileList, :60674). Its Apps Script form
#   (showmimetype gscript) is modelled above.
# - `all users print calendars … formatjson`: primaryEmail,calendarId,JSON, each user's own calendars
#   (printShowCalendars, :55691, :55800-55818); a person with Calendar off exits 73 (the C3 index).
# (`calendars <cal> print events … formatjson` is modelled above, for the Calendars screen's event search.)
# - `print drivefileacls shareddriveid <id> formatjson`: one shared drive's members (GamGUI #185, roadmap 4.7), not built
#   here yet.
case "${1:-} ${2:-} ${3:-} ${4:-}" in
  "user "*" print filelist"|"all users print calendars") not_modelled "gam $*" ;;
esac

# `gam <UserTypeEntity> show backupcodes|verificationcodes` (no options) -> text; a Builder sensitive
# read. The canned codes are what the audit must never contain.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "show" ] && { [ "${4:-}" = "backupcodes" ] || [ "${4:-}" = "verificationcodes" ]; }; then
  [ $# -eq 4 ] || invalid_arg "$5"
  check_exists "User" "$2"
  printf 'User: %s, Backup Verification Codes (2)\n  1: 11112222\n  2: 33334444\n' "$2"
  exit 0
fi

# Gmail settings reads the compromised-account check makes (GAM 7.48.30). Each acts as the person: one who isn't a user
# fails at the token (need_user), and Gmail off for them (GAM_MOCK_STATE/nogmail/<u>) is serviceNotAvailable,
# userGmailServiceNotEnabledWarning, exit 73, after GAM's "Getting <items> for <u>" and with the CSV titles alone (GAM
# writes the file at the end). Each takes only the arguments the app sends; anything else isn't modelled.
gmail_off() { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$1" ]; }
gmail_read() {  # <user> <items> <titles>: the token (its titles written on a refused one), the "Getting" line, and Gmail off
  need_user "$1" Print "$3"
  if is_quiet "$1"; then printf '%s\n' "$3"; exit 0; fi
  getting "$2" "$1"
  if gmail_off "$1"; then printf 'User: %s, Gmail Service/App not enabled\n' "$1" 1>&2; printf '%s\n' "$3"; exit 73; fi
}

# `gam user <u> print forwardingaddresses` (printShowForwardingAddresses, :78708-78760): `User,forwardingEmail,
# verificationStatus`, one row per address Gmail has, none for none. carol@ has her own (accepted) and one pending.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "forwardingaddresses" ]; then
  user=$(lower "$2")
  [ $# -eq 4 ] || not_modelled "print forwardingaddresses with $5"
  titles='User,forwardingEmail,verificationStatus'
  gmail_read "$user" "Forwarding Addresses" "$titles"
  printf '%s\n' "$titles"
  case "$user" in
    carol@example.com) printf '%s,carol.home@example.org,accepted\n%s,mailbox.backup@example.net,pending\n' "$user" "$user" ;;
  esac
  exit 0
fi

# `gam user <u> print forward` (printShowForward, :78577-78629): `User,forwardEnabled,forwardTo,disposition`, the address
# and disposition only while on. carol@ forwards to her own address; with GAM_MOCK_STATE, `forward` below keeps what it set.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "forward" ]; then
  user=$(lower "$2")
  enabledonly=""
  # `enabledonly`: the parallel mail review's per-person read (GamGUI #198): only a forwarding that is on is a row.
  if [ $# -eq 5 ] && [ "$(lower "$5")" = "enabledonly" ]; then enabledonly=1
  elif [ $# -ne 4 ]; then not_modelled "print forward with $5"; fi
  titles='User,forwardEnabled,forwardTo,disposition'
  gmail_read "$user" "Forward Enabled" "$titles"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/forward/$user" ]; then
    row="$user,$(cat "$GAM_MOCK_STATE/forward/$user")"
  else
    case "$user" in
      carol@example.com) row="$user,True,carol.home@example.org,leaveInInbox" ;;
      *) row="$user,False,," ;;
    esac
  fi
  printf '%s\n' "$titles"
  case "$row" in "$user,True,"*) printf '%s\n' "$row" ;; *) [ -n "$enabledonly" ] || printf '%s\n' "$row" ;; esac
  exit 0
fi

# `gam user <u> print sendas verifyonly` (printShowSendAs, :79158-79213): a row per address Gmail lists, the primary
# first, each signature a True/False (verifyonly). Column order approximate (`sortall`); the app reads by name. carol@
# can also send as an outside address; with GAM_MOCK_STATE, one `delete sendas` removed is left out.
sendas_deleted() { [ -n "${GAM_MOCK_STATE:-}" ] && grep -qixF -- "$2" "$GAM_MOCK_STATE/sendas_deleted/$1" 2>/dev/null; }
sendas_of() {  # <user>: each address the user can send as, beyond the primary, one per line
  case "$1" in carol@example.com) printf 'billing.desk@example.net\n' ;; esac
}
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "sendas" ]; then
  user=$(lower "$2")
  [ "$#" -eq 5 ] && [ "$5" = "verifyonly" ] || not_modelled "print sendas with ${5:-no options}"
  titles='User,displayName,isDefault,isPrimary,replyToAddress,sendAsEmail,signature,treatAsAlias,verificationStatus'
  gmail_read "$user" "SendAs Addresses" "$titles"
  printf '%s\n%s,,True,True,,%s,False,,\n' "$titles" "$user" "$user"
  sendas_of "$user" | while IFS= read -r address; do
    sendas_deleted "$user" "$address" || printf '%s,Billing Desk,False,False,,%s,False,False,accepted\n' "$user" "$address"
  done
  exit 0
fi

# `gam user <u> print signature` (printShowSignature's print mode, gam/__init__.py:79433-79499 at 7.52.04, read to the
# end): GamGUI's print_signature, the exact read ChangeCore keeps before a signature is replaced. Its CSVPrintFile's own
# titles, User, displayName, sendAsEmail, replyToAddress, isPrimary, isDefault, treatAsAlias, verificationStatus, stay
# first and in that order (`sortall` sorts only the titles a row adds). The row is the person's own send-as address
# (sendAs.get with sendAsEmail=<u>), so `signature` is a column only when Gmail's reply has the field, which an empty
# signature's doesn't; the primary address's reply has no treatAsAlias or verificationStatus (custom aliases only), so
# those cells are empty. GAM writes "Getting Signatures for <u>" first (printGettingEntityItemForWhom, Ent.SIGNATURE's
# plural; `show_gettings` is on). An address that isn't a user fails at its token (not_a_user); a refused token
# (GAM_MOCK_STATE/quiet/<u>) is GAM skipping the person without a word, the titles alone, exit 0; Gmail off is
# serviceNotAvailable, userGmailServiceNotEnabledWarning, exit 73 and the titles alone. The signature is the one the
# mock last set, in the form GAM stored it, or each fixture user's own, as `show signature` has it; written by
# gam_cell, its line breaks as they are. Only the arguments the app sends. A just-created account still being set up
# (provisioning/) isn't modelled for this read: the app never reads one, since a new hire's signature keeps nothing.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "signature" ]; then
  [ $# -eq 4 ] || not_modelled "print signature with $5"
  user=$(lower "$2")
  known_user "$user" || not_a_user "$user" Print
  titles='User,displayName,sendAsEmail,replyToAddress,isPrimary,isDefault,treatAsAlias,verificationStatus'
  if is_quiet "$user"; then printf '%s\n' "$titles"; exit 0; fi
  getting Signatures "$user"
  if gmail_off "$user"; then printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; printf '%s\n' "$titles"; exit 73; fi
  sfile="${GAM_MOCK_STATE:-}/signature/$user"
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$sfile" ]; then
    sig=$(cat "$sfile"; printf .); sig=${sig%.}
  else
    case "$user" in
      alice@example.com) sig='Best,<br>Alice' ;;
      carol@example.com) sig='Carol Clark<br>Operations' ;;
      *) sig='' ;;
    esac
  fi
  if [ -z "$sig" ]; then
    printf '%s\n' "$titles"; gam_row "$user" "" "$user" "" True True "" ""
  else
    printf '%s,signature\n' "$titles"; gam_row "$user" "" "$user" "" True True "" "" "$sig"
  fi
  exit 0
fi

# `gam user <u> delete sendas <EmailAddressEntity>` (deleteInfoSendAs, :79126-79156): "User: <u>, Delete 1 SendAs Address",
# then the address indented, "Deleted"; one Gmail doesn't list fails notFound, the primary cannotDeletePrimarySendAs
# (entityActionFailedWarning, exit 50; the API's words approximate). Only one plain address is modelled: GAM splits on
# commas and whitespace, and reads a file for a list selector.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "delete" ] && [ "${4:-}" = "sendas" ]; then
  user=$(lower "$2")
  [ $# -ge 5 ] || missing_arg "EmailAddressEntity"
  [ $# -eq 5 ] || invalid_arg "$6"
  case "$5" in *@*) ;; *) not_modelled "delete sendas $5" ;; esac
  case "$5" in *[,[:space:]]*) not_modelled "a send-as list like $5" ;; esac
  address=$(lower "$5")
  need_user "$user" Delete
  if is_quiet "$user"; then exit 0; fi
  printf 'User: %s, Delete 1 SendAs Address\n' "$user"
  if gmail_off "$user"; then printf '  User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 73; fi
  if [ "$address" = "$user" ]; then
    printf '  User: %s, SendAs Address: %s, Delete Failed: Cannot delete the primary send-as address\n' "$user" "$address" 1>&2; exit 50
  fi
  if sendas_deleted "$user" "$address" || ! sendas_of "$user" | grep -qixF -- "$address"; then
    printf '  User: %s, SendAs Address: %s, Delete Failed: Not Found\n' "$user" "$address" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then mkdir -p "$GAM_MOCK_STATE/sendas_deleted"; printf '%s\n' "$address" >> "$GAM_MOCK_STATE/sendas_deleted/$user"; fi
  printf '  User: %s, SendAs Address: %s, Deleted\n' "$user" "$address"
  exit 0
fi

# `gam print admins user <u>` (doPrintShowAdmins, :17653-17846): "Getting all Admin Role Assignments" then
# PRINT_ADMIN_TITLES and a row per role assigned to the person directly. alice@ is the super admin (_SEED_ADMIN_ROLE is
# that role's name); others hold none. An address that isn't a user is userNotFound: entityUnknownWarning, exit 56.
# `gam print admins recursive` (audit runs, plan F3): every role assignment, a group's expanded to a row per member user with
# assignedToUser and assignedToGroup both set (doPrintShowAdmins, 7.52.04 :18071-18198; PRINT_ADMIN_TITLES). admin@ and alice@
# are super admins directly; the it-admins@ group holds help desk admin and its member is bob@, who is suspended; a service
# account holds a role too, a row with no person. GAM_MOCK_STATE/denied/admins is ClientAPIAccessDeniedExit, 12, before any
# row. GAM_MOCK_STATE/admin_unnamed adds holders GAM couldn't name: _setNamesFromIds asks convertUIDtoEmailAddressWithType,
# whose lookup passes over forbidden, badRequest, backendError, systemError and serviceNotAvailable, so the bare ID comes back
# as type `unknown`: assignedToUnknown True, no address, exit 0 without a word. carol@'s ID (the directory has it), and an
# it-admins@ member expanded by `recursive` that no read can name. GamGUI's handler at db579c7, with this mock's directory.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "admins" ] && [ "${3:-}" = "recursive" ]; then
  [ $# -eq 3 ] || not_modelled "print admins recursive with $4"
  printf 'Getting all Admin Role Assignments\n' 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/admins" ]; then
    printf '\nERROR: Not Authorized to access this resource/api\n' 1>&2; exit 12
  fi
  printf 'roleAssignmentId,roleId,role,assignedTo,assignedToUser,assignedToGroup,assignedToServiceAccount,assignedToUnknown,'
  printf 'scopeType,orgUnitId,orgUnit,expirationDetails.expireTime\n'
  printf '9170001,9170000,_SEED_ADMIN_ROLE,100000000000000000009,admin@example.com,,,False,CUSTOMER,,,\n'
  printf '9170002,9170000,_SEED_ADMIN_ROLE,100000000000000000001,alice@example.com,,,False,CUSTOMER,,,\n'
  printf '9170003,9170005,_HELP_DESK_ADMIN_ROLE,100000000000000000002,bob@example.com,it-admins@example.com,,False,CUSTOMER,,,\n'
  printf '9170004,9170006,_GROUPS_ADMIN_ROLE,104455,,,reports-bot@example-project.iam.gserviceaccount.com,False,CUSTOMER,,,\n'
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/admin_unnamed" ]; then
    printf '9170005,9170007,_USER_MANAGEMENT_ADMIN_ROLE,100000000000000000003,,,,True,CUSTOMER,,,\n'
    printf '9170006,9170005,_HELP_DESK_ADMIN_ROLE,100000000000000000077,,it-admins@example.com,,True,CUSTOMER,,,\n'
  fi
  exit 0
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "admins" ]; then
  [ "${3:-}" = "user" ] && [ $# -eq 4 ] || not_modelled "print admins ${3:-} ${5:-}"
  user=$(lower "$4")
  printf 'Getting all Admin Role Assignments\n' 1>&2
  in_directory "$user" || does_not_exist "Administrator" "$4"
  printf 'roleAssignmentId,roleId,role,assignedTo,assignedToUser,assignedToGroup,assignedToServiceAccount,assignedToUnknown,'
  printf 'scopeType,orgUnitId,orgUnit,expirationDetails.expireTime\n'
  # Ported from GamGUI #183: under GAM_MOCK_STATE an assignment `delete admin` removed is gone.
  case "$user" in alice@example.com)
    if [ -z "${GAM_MOCK_STATE:-}" ] || ! grep -qx 9170001 "$GAM_MOCK_STATE/admins_deleted" 2>/dev/null; then
      printf '9170001,9170000,_SEED_ADMIN_ROLE,1001,alice@example.com,,,False,CUSTOMER,,,\n'
    fi ;;
  esac
  exit 0
fi
# `gam delete admin <RoleAssignmentId>` (doDeleteAdmin at the 7.52.04 tag): exactly one argument, then the API. An ID Google
# doesn't have is notFound/invalidInput -> entityActionFailedWarning on stderr, exit ACTION_FAILED_RC (50); the assignments
# are the ones `print admins` lists. Under GAM_MOCK_STATE a deleted one is gone from `print admins user` and a second delete
# fails the same way. (Ported from GamGUI #183.)
if [ "${1:-}" = "delete" ] && [ "${2:-}" = "admin" ]; then
  [ -n "${3:-}" ] || missing_arg "RoleAssignmentId"
  [ $# -eq 3 ] || invalid_arg "$4"
  gone=""
  if [ -n "${GAM_MOCK_STATE:-}" ] && grep -qx "$3" "$GAM_MOCK_STATE/admins_deleted" 2>/dev/null; then gone=1; fi
  case "$3" in
    9170001|9170002|9170003|9170004|9170005) ;;
    *) gone=1 ;;
  esac
  if [ -n "$gone" ]; then
    printf 'Admin Role Assignment: %s, Delete Failed: Does not exist\n' "$3" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then printf '%s\n' "$3" >> "$GAM_MOCK_STATE/admins_deleted"; fi
  printf 'Admin Role Assignment: %s, Deleted\n' "$3"
  exit 0
fi
# `gam update alias|aliases <EmailAddressEntity> user|group|target <UniqueID>|<EmailAddress> [notargetverify]
#  [waitafterdelete <Integer>]` (doCreateUpdateAliases at the 7.52.04 tag): the new owner is checked first (entityUnknownWarning,
# 56, nothing changed), then the alias deleted from whoever holds it (one no user has: "User Alias: <a>, Does not exist", 56),
# then added to the new owner. An alias with *addfail* in it is the add refused after the delete: the alias is on nobody, exit
# 50. The aliases are the directory's (print_users.json); a user target only, the one the app sends. (Ported from GamGUI #183.)
if [ "${1:-}" = "update" ] && { [ "${2:-}" = "alias" ] || [ "${2:-}" = "aliases" ]; }; then
  [ -n "${3:-}" ] || missing_arg "EmailAddressEntity"
  case "${4:-}" in
    user) ;;
    group|target) not_modelled "update alias to a $4" ;;
    "") missing_arg "user|group|target" ;;
    *) invalid_choice "$4" "user|group|target" ;;
  esac
  [ -n "${5:-}" ] || missing_arg "UniqueID|EmailAddress"
  alias=$(lower "$3"); to=$(lower "$5"); shift 5
  while [ $# -gt 0 ]; do
    case "$1" in
      notargetverify|waitafterdelete) not_modelled "update alias with $1" ;;   # GAM bounds waitafterdelete to 2..10
      *) invalid_arg "$1" ;;
    esac
  done
  in_directory "$to" || does_not_exist "Alias Target" "$to"
  case "$alias" in *addfail*) ;; *)
    grep -o '"aliases": \[[^]]*\]' "$GAM_MOCK_FIXTURES/print_users.json" | grep -qF "\"$alias\"" || does_not_exist "User Alias" "$alias" ;;
  esac
  printf 'User Alias: %s, Deleted\n' "$alias"
  case "$alias" in *addfail*)
    printf 'User Alias: %s, User: %s, Add Failed: Invalid alias\n' "$alias" "$to" 1>&2; exit 50 ;;
  esac
  printf 'User Alias: %s, User: %s, Added\n' "$alias" "$to"
  exit 0
fi

# `gam user <email> print delegates` (no formatjson) -> THAT user's delegates as plain CSV, like real GAM.
# printShowDelegates (gam/__init__.py:77232-77313) says "Getting all Delegates for <user>" first; Gmail off
# for the user (a GAM_MOCK_STATE/nogmail/<user> marker) is Gmail's "Mail service not enabled", read as
# serviceNotAvailable (gamlib/glgapi.py:311) and reported by userGmailServiceNotEnabledWarning (:2533,
# :2498-2502), exit 73; the CSV header is still written, with no rows.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "delegates" ]; then
  # `shownames`: the parallel mail review's per-person read (GamGUI #198), names as `all users … shownames` gives them.
  if [ $# -eq 5 ] && [ "$(lower "$5")" = "shownames" ]; then
    user=$(lower "$2")
    titles='User,delegateName,delegateAddress,delegationStatus'
    gmail_read "$user" "all Delegates" "$titles"
    printf '%s\n' "$titles"
    for d in $(delegates_of "$user"); do
      name=$(sed -n "s/.*\"primaryEmail\": \"$d\", \"name\": {\"givenName\": \"\([^\"]*\)\", \"familyName\": \"\([^\"]*\)\".*/\1 \2/p" \
        "$GAM_MOCK_FIXTURES/print_users.json")
      printf '%s,%s,%s,accepted\n' "$user" "${name:-$d}" "$d"
    done
    exit 0
  fi
  [ $# -eq 4 ] || invalid_arg "$5"
  need_user "$2" Print "User,delegateAddress,delegationStatus"
  printf 'Getting all Delegates for %s\n' "$2" 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$2" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$2" 1>&2
    printf 'User,delegateAddress,delegationStatus\n'
    exit 73
  fi
  printf 'User,delegateAddress,delegationStatus\n'
  delegates_of "$2" | while IFS= read -r d; do
    if [ -n "$d" ]; then printf '%s,%s,accepted\n' "$2" "$d"; fi
  done
  exit 0
fi

# `gam user <u> print filters labelidsonly formatjson` (printShowFilters, :77655-77712) -> CSV, each filter's
# flattened columns (in GAM's sort order) then its JSON. `user_filters/<u>.csv` is that output as GAM would print it;
# with GAM_MOCK_STATE, a filter `delete filters` removed is left out (the header stays the fixture's, where GAM keeps
# only the columns of rows written: the app reads the JSON). None: GAM's titles alone, `User,id`. As the person:
# "Getting Filters for <u>" first; Gmail off is userGmailServiceNotEnabledWarning, exit 73, then the titles.
deleted_filter() { [ -n "${GAM_MOCK_STATE:-}" ] && grep -qxF "$2" "$GAM_MOCK_STATE/filters_deleted/$1" 2>/dev/null; }
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && [ "${4:-}" = "filters" ]; then
  user=$(lower "$2"); shift 4
  [ "$*" = "labelidsonly formatjson" ] || not_modelled "print filters with $*"
  need_user "$user" Print
  printf 'Getting Filters for %s\n' "$user" 1>&2
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; printf 'User,id\n'; exit 73
  fi
  file="$GAM_MOCK_FIXTURES/user_filters/$user.csv"; rows=""
  if [ -f "$file" ]; then
    while IFS= read -r row; do
      id=$(printf '%s' "$row" | cut -d, -f2)
      deleted_filter "$user" "$id" || rows="$rows$row
"
    done <<EOF_ROWS
$(tail -n +2 "$file")
EOF_ROWS
  fi
  if [ -n "$rows" ]; then head -n 1 "$file"; printf '%s' "$rows"; else printf 'User,id\n'; fi
  exit 0
fi

# `gam user <u> delete filters <FilterIDEntity>` (deleteFilters, :77581-77604): "User: <u>, Delete <n> Filter(s)",
# then each in turn, indented, "User: <u>, Filter: <id>, Deleted (j/n)"; one Gmail doesn't have fails "Delete Failed:
# Not Found" (the API's words, approximate) and the rest are still deleted, exit 50 at the end. An empty list is
# NO_ENTITIES_FOUND_RC (60) after the count line; Gmail off, the count line, then the indented warning, exit 73.
# Not modelled, so never answered more kindly than GAM: whitespace (Python's split takes more than sh's, and getChoice
# strips it first) or anything but ASCII letters, digits, `_`, `-` and commas; and a list selector word (file, csv,
# csvfile, csvkmd, csvsubkey, csvdata, ignoring case, `_` and `-`), which GAM reads a file from (getEntityList).
if [ "${1:-}" = "user" ] && [ "${3:-}" = "delete" ] && [ "${4:-}" = "filters" ]; then
  user=$(lower "$2")
  [ $# -ge 5 ] || missing_arg "FilterIDEntity"
  [ $# -eq 5 ] || invalid_arg "$6"
  case "$5" in *[!A-Za-z0-9_,-]*) not_modelled "a filter ID list like $5" ;; esac
  case "$(lower "$5" | tr -d '_-')" in csvkmd|csvsubkey|csv|csvfile|file|csvdata) not_modelled "delete filters from $5" ;; esac
  need_user "$user" Delete
  if is_quiet "$user"; then exit 0; fi
  set -f; ids=$(printf '%s' "$5" | tr ',' ' '); set +f
  n=$(printf '%s\n' $ids | grep -c . || true); i=0; failed=""
  if [ "$n" -eq 1 ]; then noun=Filter; else noun=Filters; fi
  printf 'User: %s, Delete %s %s\n' "$user" "$n" "$noun"
  [ "$n" -gt 0 ] || exit 60
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf '  User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 73
  fi
  for id in $ids; do
    i=$((i + 1)); of=""; [ "$n" -gt 1 ] && of=" ($i/$n)"
    if deleted_filter "$user" "$id" || ! grep -q "^[^,]*,$id," "$GAM_MOCK_FIXTURES/user_filters/$user.csv" 2>/dev/null; then
      printf '  User: %s, Filter: %s, Delete Failed: Not Found%s\n' "$user" "$id" "$of" 1>&2; failed=1; continue
    fi
    if [ -n "${GAM_MOCK_STATE:-}" ]; then mkdir -p "$GAM_MOCK_STATE/filters_deleted"; printf '%s\n' "$id" >> "$GAM_MOCK_STATE/filters_deleted/$user"; fi
    printf '  User: %s, Filter: %s, Deleted%s\n' "$user" "$id" "$of"
  done
  [ -z "$failed" ] || exit 50
  exit 0
fi

# `gam user <admin> check serviceaccount (scope|scopes <APIScopeURLList>)*`, as the vendored 7.48.11
# build's checkServiceAccount prints it: `{label:73} PASS`, then each scope checked, sorted, as
# `  {scope:73} PASS (j/n)`. A scope asked for must be a SERVICE-ACCOUNT scope (lowercased, commas or
# spaces between) or GAM exits with an invalid choice — admin.directory.* are client-access scopes (the
# admin token, `gam oauth create`) and are refused here as GAM refuses them. The simulated tenant
# authorized exactly the scopes GamGUI pre-fills (core/setup.py DWD_SCOPES), and the Sheets one Setup's link offers for
# a read's export to a Sheet (plan F4), less any listed in GAM_MOCK_STATE/dwd_missing, which a todrive upload reads too.
# A bare check asks about GAM's own larger default set, so its extra scopes FAIL and GAM exits SCOPES_NOT_AUTHORIZED_RC (10).
# A `*partialdwd*` admin's tenant authorized all of those but gmail.settings.sharing and tasks. On a FAIL,
# checkServiceAccount appends userinfo.email to the scopes checked and prints SCOPE_AUTHORIZATION_FAILED
# with the short link and the admin.google.com one (clientScopeToAdd = those scopes, sorted; authuser =
# the admin) — all on STDOUT (printLine), nothing on stderr — then exits SCOPES_NOT_AUTHORIZED_RC (10).
# The exit codes are the build's *_RC values; tests/test_gam_exit_codes.py holds them to it.
SA_AUTHORIZED="https://mail.google.com/ https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/drive https://www.googleapis.com/auth/gmail.modify https://www.googleapis.com/auth/gmail.settings.basic https://www.googleapis.com/auth/gmail.settings.sharing https://www.googleapis.com/auth/spreadsheets https://www.googleapis.com/auth/tasks"
# A sample of GAM's other default-on service-account scopes (gamlib glapi _SVCACCT_SCOPES).
SA_OTHER="https://www.googleapis.com/auth/documents https://www.googleapis.com/auth/drive.activity https://www.googleapis.com/auth/forms.body https://www.googleapis.com/auth/keep"
if [ "${1:-}" = "user" ] && [ "${3:-}" = "check" ] && [ "${4:-}" = "serviceaccount" ]; then
  sa_user="$2"; shift 4
  asked=""
  while [ $# -gt 0 ]; do
    case "$1" in
      scope|scopes)
        need_value $# "APIScopeURLList"
        [ -n "$2" ] || empty_arg "APIScopeURLList"
        for s in $(printf '%s' "$2" | tr 'A-Z,' 'a-z '); do
          case " $SA_AUTHORIZED $SA_OTHER " in
            *" $s "*) asked="$asked $s" ;;
            *) invalid_choice "$s" "$(printf '%s' "$SA_AUTHORIZED $SA_OTHER" | tr ' ' '|')" ;;
          esac
        done
        shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ -n "$asked" ] || asked="$SA_AUTHORIZED $SA_OTHER"
  checked=$(printf '%s\n' $asked | sort -u)
  n=$(printf '%s\n' "$checked" | wc -l | tr -d ' ')
  # A rejected service-account key (deleted or rotated in the Cloud console): the key row FAILs and GAM
  # stops before any scope is checked — no delegation table, no link. invalidOauth2serviceJsonExit then
  # writes its error and instructions to stderr and exits OAUTH2SERVICE_JSON_REQUIRED_RC (16).
  case "$sa_user" in
    *badkey*)
      printf '%-73s %s\n' "System time status" "PASS" \
        "Service Account Private Key Authentication" "FAIL"
      printf '\nERROR: Service Account OAuth2 File: %s, Does not exist or has invalid format, Authentication\n' \
        "$GAMCFGDIR/oauth2service.json" 1>&2
      printf 'Please run\n\ngam create|use project\ngam user <user> update serviceaccount\n\nto create and authorize a Service account.\n' 1>&2
      exit 16 ;;
  esac
  printf '%-73s %s\n' "System time status" "PASS" \
    "Service Account Private Key Authentication" "PASS" \
    "Service Account Private Key age; Google recommends rotating keys on a routine basis" "PASS"
  printf 'Domain-wide Delegation authentication:, User: %s, Scopes: %s\n' "$sa_user" "$n"
  granted="$SA_AUTHORIZED"
  case "$sa_user" in
    *partialdwd*) granted=$(printf '%s\n' $SA_AUTHORIZED | grep -v -e '/gmail\.settings\.sharing$' -e '/tasks$' | tr '\n' ' ') ;;
  esac
  j=0; failed=0
  for s in $checked; do
    j=$((j + 1))
    case " $granted " in *" $s "*) st=PASS ;; *) st=FAIL; failed=1 ;; esac
    if [ "$st" = PASS ] && dwd_missing "$s"; then st=FAIL; failed=1; fi
    printf '  %-73s %s (%d/%d)\n' "$s" "$st" "$j" "$n"
  done
  if [ "$failed" = 1 ]; then
    to_add=$(printf '%s\n' $checked https://www.googleapis.com/auth/userinfo.email | sort -u | paste -sd, -)
    printf '\nSome scopes FAILED or should be DISABLED!\nTo update authorization, please go to the following link in your browser:\n%s\n    %s\n\n' \
      "https://gam-shortn.appspot.com/mockdwd" \
      "https://admin.google.com/ac/owl/domainwidedelegation?clientScopeToAdd=$to_add&clientIdToAdd=1234567890&overwriteClientId=true&authuser=$sa_user"
    printf '%s\n' "You will be directed to the Google Workspace admin console Security > API Controls > Domain-wide Delegation page" \
      'The "Add a new Client ID" box will open' 'Make sure that "Overwrite existing client ID" is checked' 'Click AUTHORIZE' \
      "When the box closes you're done" \
      'After authorizing it may take some time for this test to pass so wait a few moments and then try this command again.' '' ''
    exit 10
  fi
  printf '\nAll scopes PASSED!\n\nService Account Client name: 1234567890 is fully authorized.\n\n'
  exit 0
fi

# `gam print datatransfers [olduser <email>]` (doPrintShowDataTransfers) -> CSV, a row per application of each transfer, under
# DATA_TRANSFER_SORT_TITLES; the header alone is `id` (CSVPrintFile(['id'], ...)). An old owner who isn't a user is
# entityDoesNotExistExit; any other option isn't modelled, and an unknown one is unknownArgumentExit. A *pending* address has an in-flight
# transfer, GAM_MOCK_STATE/datatransfers/<email> is that person's CSV (a transfer made since, or finished), and GAM_MOCK_STATE/notransfers
# is the API refusing the read (entityActionFailedExit).
# GamGUI #178 (at the 7.52.04 tag): the transfer apps are read first, before any option (getTransferApplications): refused,
# accessErrorExit, INVALID_DOMAIN_RC 61, no CSV (GAM_MOCK_STATE/denied/transferapps); the transfers list refused,
# entityActionFailedExit, ACTION_FAILED_RC 50, no CSV (GAM_MOCK_STATE/denied/datatransfers). Bare (a named report run on
# Reports, plan F7a): the domain's transfers, mock_gam/datatransfers_all.csv (a row an application of a transfer, GAM's sort
# titles then each transfer param); GAM_MOCK_STATE/no_transfers is none, the `id` title alone.
if [ "${1:-}" = "print" ] && [ "${2:-}" = "datatransfers" ]; then
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/transferapps" ]; then
    echo "ERROR: Access Denied: Domain: example.com, Customer ID: C03az79cb" 1>&2; exit 61
  fi
  if [ $# -eq 2 ]; then
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/denied/datatransfers" ]; then
      echo "ERROR: Transfer Request: , Failed: Forbidden" 1>&2; exit 50
    fi
    if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/no_transfers" ]; then echo "id"; exit 0; fi
    cat "$GAM_MOCK_FIXTURES/datatransfers_all.csv"
    exit 0
  fi
  shift 2; old=""
  while [ $# -gt 0 ]; do
    case "$(lower "$1")" in
      olduser|oldowner) [ $# -ge 2 ] || missing_arg "EmailAddress"; old=$(lower "$2"); shift 2 ;;
      newuser|newowner|status|delimiter|todrive|addcsvdata) not_modelled "print datatransfers with $1" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/notransfers" ]; then echo "Transfer Request Print Failed: Backend Error" 1>&2; exit 50; fi
  case "$old" in *pending*) cat "$GAM_MOCK_FIXTURES/datatransfers_pending.csv"; exit 0 ;; esac
  if [ -n "$old" ]; then known_user "$old" || does_not_exist "User" "$old"; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/datatransfers/$old" ]; then cat "$GAM_MOCK_STATE/datatransfers/$old"; exit 0; fi
  echo id
  exit 0
fi

# `gam user <u> print vaultholds|holds` (printShowUserVaultHolds, :45612-45690) -> CSV, no formatjson: every
# open matter's holds that name the person or an org unit above them, `User,matterId,matterName,holdId,name,
# orgUnitId,orgUnitPath` (its titles in their given order: `sortall` re-inserts each as given), the header alone
# for none. `vault_holds.csv` holds the rows. GAM acts as the admin throughout: it lists the open matters and their
# holds first, so a Vault refusal fails before anything prints, entityActionFailedWarning "Vault Hold Print Failed:
# <reason>", ACTION_FAILED_RC (50), modelled by `$GAM_MOCK_STATE/novault` (the reason is the API's; a token
# whose file names no Vault scope exits 15 earlier); then it reads each person's org units with the Directory, and
# one who isn't a user ends it: the command echo, "ERROR: User: <u>, Does not exist", ENTITY_DOES_NOT_EXIST_RC
# (getAllParentOrgUnitsForUser -> entityDoesNotExistExit, :1762-1768, :800-805).
if [ "${1:-}" = "user" ] && [ "${3:-}" = "print" ] && { [ "${4:-}" = "vaultholds" ] || [ "${4:-}" = "holds" ]; }; then
  user=$(lower "$2"); shift 4
  if [ $# -gt 0 ]; then
    case "$1" in todrive) not_modelled "print vaultholds todrive" ;; *) invalid_arg "$1" ;; esac
  fi
  # A read that waits, for a test to do something while it runs: until GAM_MOCK_STATE/slowvault is gone, at most a minute.
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    waited=0
    while [ -e "$GAM_MOCK_STATE/slowvault" ] && [ "$waited" -lt 600 ]; do sleep 0.1; waited=$((waited + 1)); done
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/novault" ]; then
    echo "Vault Hold Print Failed: Request had insufficient authentication scopes." 1>&2; exit 50
  fi
  if ! known_user "$user"; then
    printf 'Command: gam %s\n\nERROR: User: %s, Does not exist\n' "$ARGS" "$user" 1>&2; exit 56
  fi
  echo "User,matterId,matterName,holdId,name,orgUnitId,orgUnitPath"
  grep -i "^$user," "$GAM_MOCK_FIXTURES/vault_holds.csv" || true
  # A hold set since (GAM_MOCK_STATE/vault_holds.csv, the same rows).
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/vault_holds.csv" ]; then grep -i "^$user," "$GAM_MOCK_STATE/vault_holds.csv" || true; fi
  exit 0
fi

# ================================ writes (strict) ================================================

# <UserAttribute>* plus the notify clause, as `gam create|add user` / `gam update user` take them. Only
# the attributes GamGUI emits are modelled; anything else is an invalid argument.
check_user_attrs() {
  phone_primary="" org_primary=""
  while [ $# -gt 0 ]; do
    case "$1" in
      phone|phones)
        # Grammar 5886-5890, 5911: `phone clear`, or `phone [type <type>|custom <String>] [value <String>]
        # notprimary|primary`, as getUserAttributes reads it (gam/__init__.py:47476-47489, 47135-47171 at 7.48.30): a type
        # GAM doesn't know is kept as a custom type, so any word passes; `custom` needs a name that isn't blank; a second
        # primary is a usage error (appendItemToBodyList); an empty value is dropped, not refused, and none at all stops GAM.
        shift
        if [ "${1:-}" = "clear" ]; then shift; continue; fi
        phone_value="" phone_kept=""
        while :; do
          case "${1:-}" in
            type)
              need_value $# "phone type"
              if [ "$(lower "$2" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" = custom ]; then
                case "${3:-}" in *[![:space:]]*) shift 3 ;; *) missing_arg "custom attribute type" ;; esac
              else
                shift 2
              fi ;;
            value) need_value $# "String"; phone_value=1; if [ -n "$2" ]; then phone_kept=1; fi; shift 2 ;;
            primary|notprimary)
              # No `value` at all: appendItemToBodyList reads itemValue['value'] and GAM stops on the KeyError (the
              # traceback approximate). A value given empty is dropped, so its primary counts for nothing.
              if [ -z "$phone_value" ]; then
                printf 'Traceback (most recent call last):\n  File "gam/__init__.py", in appendItemToBodyList\nKeyError: %s\n' "'value'" 1>&2
                exit 1
              fi
              if [ "$1" = primary ] && [ -n "$phone_kept" ]; then
                [ -z "$phone_primary" ] || usage_error "Multiple phones are marked primary, only one can be primary"
                phone_primary=1
              fi
              shift; break ;;
            "") missing_arg "notprimary|primary" ;;
            *) invalid_arg "$1" ;;
          esac
        done ;;
      suspended|suspend|changepassword|changepasswordatnextlogin|archived|archive)
        need_value $# "Boolean"; need_bool "$2"; shift 2 ;;
      password)
        # Grammar 5850-5853: GAM reads these words as keywords, whatever their case, never as the password. `prompt` and
        # `uniqueprompt` read the password from the terminal, which the app's gam has none of: refused here (the wording
        # is the mock's own, not GAM's), so a value that is one of them can't pass as set (review 2026-10-21).
        need_value $# "Password"
        case "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')" in
          random|uniquerandom) shift 2; case "${1:-}" in [0-9]*) shift ;; esac ;;
          blocklogin) shift 2 ;;
          prompt|uniqueprompt) invalid_arg "password $2 needs a terminal" ;;
          *) shift 2 ;;
        esac ;;
      firstname|givenname|lastname|familyname)
        # getUserAttributes reads a name with getString(maxLen=60): longer is a usage error, which echoes
        # the whole command line, password and all (gam/__init__.py:46937-46941, getString 1854-1864).
        need_value $# "String"
        [ "$(code_points "$2")" -le 60 ] || invalid_arg "Expected <string length 0<=x<=60 for String>"
        shift 2 ;;
      displayname|recoveryemail|recoveryphone|ou|org|orgunitpath)
        need_value $# "String"; shift 2 ;;
      gal|includeinglobaladdresslist)  # [<Boolean>]: getBoolean's optional form, true when bare (grammar 5843)
        shift; if is_bool "${1:-}"; then shift; fi ;;
      notify|subject|notifypassword|from|mailbox|replyto|message|textmessage|htmlmessage)
        need_value $# "String"; shift 2 ;;
      notifyrecoveryemail|ignorenullpassword) shift ;;
      html) shift; if is_bool "${1:-}"; then shift; fi ;;
      organization)
        shift
        if [ "${1:-}" = "clear" ]; then shift; continue; fi
        # Grammar `organization clear`, or `organization [type domain_only|school|unknown|work] [customtype <String>] [<field>
        # <String>]* [fulltimeequivalent <Integer>] notprimary|primary`, as getUserAttributes reads it: the type one of its four
        # (any other is refused here), fulltimeequivalent an integer 0..100000, and a second primary a usage error (ported
        # from GamGUI #184).
        while :; do
          case "${1:-}" in
            type)
              need_value $# "organization type"
              case "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')" in domain_only|school|unknown|work) ;; *) invalid_choice "$2" "domain_only|school|unknown|work" ;; esac
              shift 2 ;;
            fulltimeequivalent)
              need_value $# "Integer"
              case "$2" in ""|*[!0-9]*) invalid_arg "Expected <0<=x<=100000>" ;; esac
              [ "$2" -le 100000 ] || invalid_arg "Expected <0<=x<=100000>"
              shift 2 ;;
            customtype|name|title|department|symbol|costcenter|costcentre|location|description|domain)
              need_value $# "String"; shift 2 ;;
            primary)
              [ -z "${org_primary:-}" ] || usage_error "Multiple organizations are marked primary, only one can be primary"
              org_primary=1; shift; break ;;
            notprimary) shift; break ;;
            "") missing_arg "notprimary|primary" ;;
            *) invalid_arg "$1" ;;
          esac
        done ;;
      *) invalid_arg "$1" ;;
    esac
  done
}

# `gam create user <email> <UserAttribute>* [notify ...]` -> new account. An address already taken fails
# as doCreateUser's `except GAPI.duplicate` does: duplicateAliasGroupUserWarning names what holds it (a
# user, a user's alias, a group), exit ENTITY_DUPLICATE_RC (gam/__init__.py:2583-2612, 47315-47322, 356).
# Taken: a directory user, one of their aliases, a group, an account created earlier in this state, or
# an *exists* address. An org unit that doesn't exist fails the whole command (entityActionFailedExit,
# 47325-47326: ERROR_PREFIX, exit 50); GAM makes the path absolute first, which changes nothing here.
# Both found in GAM's source, not captured from a tenant (failure-log 2026-10-12).
duplicate_of() {  # <address, lowercased>: what GAM names as holding it, or nothing
  if in_directory "$1" || case "$1" in *exists*) true ;; *) false ;; esac \
     || { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/created/$1" ]; }; then
    printf 'User: %s' "$1"; return
  fi
  while IFS= read -r record; do
    case "$(printf '%s' "$record" | sed -n 's/.*"aliases": \[\([^]]*\)\].*/\1/p')" in
      *"\"$1\""*) printf 'User Alias: %s, User: %s' "$1" "$(json_text primaryEmail "$record")"; return ;;
    esac
  done < "$GAM_MOCK_FIXTURES/print_users.json"
  if is_group "$1"; then printf 'Group: %s' "$1"; fi
}
if { [ "${1:-}" = "create" ] || [ "${1:-}" = "add" ]; } && [ "${2:-}" = "user" ]; then
  [ -n "${3:-}" ] || missing_arg "EmailAddress"
  user=$(printf '%s' "$3" | LC_ALL=C tr 'A-Z' 'a-z'); shift 3
  check_user_attrs "$@"
  org=""
  while [ $# -gt 0 ]; do case "$1" in ou|org|orgunitpath) org="$2"; shift 2 ;; *) shift ;; esac; done
  held=$(duplicate_of "$user")
  if [ -n "$held" ]; then
    printf 'User: %s, Create Failed: Duplicate, %s\n' "$user" "$held" 1>&2
    exit 57
  fi
  case "$(printf '%s' "$org" | LC_ALL=C tr 'A-Z' 'a-z')" in
    *missing*|*nonexistent*) printf '\nERROR: User: %s, Create Failed: Invalid Organizational Unit\n' "$user" 1>&2; exit 50 ;;
  esac
  case "$user" in
    # Seen live 2026-09-30, when the subscription had no free license.
    *userlimit*) echo "ERROR: User: $user, Create Failed: Domain user limit reached. Contact Support." 1>&2; exit 50 ;;
  esac
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/created"
    : > "$GAM_MOCK_STATE/created/$user"
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/new_account_lag" ]; then
    mkdir -p "$GAM_MOCK_STATE/provisioning"
    cp "$GAM_MOCK_STATE/new_account_lag" "$GAM_MOCK_STATE/provisioning/$user"
  fi
  echo "User: $user, Added"
  exit 0
fi

# Ported from GamGUI's mock (#189): create admin, rename a user, delete a group.
# Until GamGUI #169's org-unit handlers land here (roadmap 4.2): `create admin ... org_unit` resolves the unit as GAM does.
if ! command -v org_path >/dev/null 2>&1; then
org_path() {  # getOrgUnitItem: `root` is the top-level unit, anything else is made absolute
  case "$1" in root) printf '/' ;; /*) printf '%s' "$1" ;; *) printf '/%s' "$1" ;; esac
}
fi
if ! command -v is_org_unit >/dev/null 2>&1; then
is_org_unit() { [ "$1" = "/" ] || org_units | grep -qxF -- "$1"; }
fi
# `gam create admin <EmailAddress> <RoleItem> customer|(org_unit <OrgUnitItem>)` (roadmap 5.1; doCreateAdmin, getRoleId at
# the 7.52.05 tag), in GAM's order: the holder (a user, else a group; neither ends the command, entityDoesNotExistExit, 56),
# the role by its name as roles.list gives it, without case (one it doesn't have is a usage error listing the names, 2),
# then the scope (an org unit it can't find ends it too, 56). Google refuses a role the holder has at that scope (Duplicate)
# and Super Admin over one org unit (invalid), both entityActionFailedWarning, 50. GAM_MOCK_STATE/admin_internal_error is
# Google's internalError, which GAM passes over: exit 0, no word, whether or not it was given. Under GAM_MOCK_STATE each
# grant is kept in admins_created and a second is Duplicate. Wording approximate.
if [ "${1:-}" = "create" ] && [ "${2:-}" = "admin" ]; then
  { [ $# -eq 5 ] && [ "$5" = customer ]; } || { [ $# -eq 6 ] && [ "$5" = org_unit ]; } \
    || not_modelled "create admin other than <holder> <role> customer|org_unit <unit>"
  holder=$(lower "$3")
  if known_user "$holder"; then kind=User; elif is_group "$holder"; then kind=Group; else does_not_exist_exit "User" "$holder"; fi
  role_names="_groups_admin_role|_help_desk_admin_role|_seed_admin_role|_user_management_admin_role"
  case "$(lower "$4")" in
    _groups_admin_role|_help_desk_admin_role|_seed_admin_role|_user_management_admin_role) ;;
    *) invalid_choice "$4" "$role_names" ;;
  esac
  scope=CUSTOMER
  if [ "$5" = org_unit ]; then
    unit=$(org_path "$6")
    is_org_unit "$unit" || does_not_exist_exit "Organizational Unit" "$6"
    scope="ORG_UNIT $unit"
    if [ "$(lower "$4")" = _seed_admin_role ]; then
      printf 'Administrator: %s, Create Failed: Invalid Input: scope type\n' "$3" 1>&2; exit 50
    fi
  fi
  grant="$holder	$(lower "$4")	$scope"
  if { [ "$holder" = alice@example.com ] && [ "$(lower "$4")" = _seed_admin_role ] && [ "$scope" = CUSTOMER ]; } \
     || { [ -n "${GAM_MOCK_STATE:-}" ] && grep -qxF -- "$grant" "$GAM_MOCK_STATE/admins_created" 2>/dev/null; }; then
    printf 'Administrator: %s, Admin Role: %s, Create Failed: Duplicate\n' "$3" "$4" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/admin_internal_error" ]; then exit 0; fi
  [ -z "${GAM_MOCK_STATE:-}" ] || printf '%s\n' "$grant" >> "$GAM_MOCK_STATE/admins_created"
  printf 'Admin Role Assignment: 9170100, Created: %s %s, Admin Role %s, Scope %s\n' "$kind" "$3" "$4" "$scope"
  exit 0
fi
# `gam update user <UserItem> primaryemail <EmailAddress> noactionifalias` (roadmap 5.1; updateUsers and
# verifyUserPrimaryEmail at the 7.52.05 tag). Only the app's shape. noactionifalias reads the account first: an address no
# account has (a group's too: it is users.get) is entityUnknownWarning (56), one that is an alias is "Not Performed" (51) and nothing changes. A new address
# someone holds (a user, a user's alias, a group, one renamed to earlier in this state, an *exists* address) is Google's
# duplicate, caught as entityActionFailedWarning naming both addresses: ACTION_FAILED_RC (50), not 57 as a create is. A
# new address outside the tenant's domains is Google's refusal, 50 too. Under GAM_MOCK_STATE renamed.tsv keeps each rename,
# and the old address then reads as the new one's alias. Wording approximate (Act/Msg strings aren't in the source read).
renamed_to() { [ -n "${GAM_MOCK_STATE:-}" ] && awk -F '\t' -v a="$1" '$1 == a { n = $2 } END { if (n) print n; else exit 1 }' "$GAM_MOCK_STATE/renamed.tsv" 2>/dev/null; }
renamed_from() { [ -n "${GAM_MOCK_STATE:-}" ] && awk -F '\t' -v a="$1" '$2 == a { f = 1 } END { exit !f }' "$GAM_MOCK_STATE/renamed.tsv" 2>/dev/null; }
if [ "${1:-}" = "update" ] && [ "${2:-}" = "user" ] && [ "$(lower "${4:-}")" = "primaryemail" ]; then
  { [ $# -eq 6 ] && [ "$6" = noactionifalias ]; } || not_modelled "update user <u> primaryemail <new> without noactionifalias last"
  old=$(lower "$3"); new=$(lower "$5")
  if renamed_to "$old" >/dev/null; then held="User Alias: $old"
  elif renamed_from "$old"; then held="User: $old"
  else held=$(duplicate_of "$old"); fi
  case "$held" in
    "User: "*) ;;
    "User Alias: "*) printf 'User: %s, Update Not Performed: Not a primary email address\n' "$old" 1>&2; exit 51 ;;
    *) does_not_exist "User" "$old" ;;
  esac
  taken=$(duplicate_of "$new")
  if [ -n "$taken" ] || renamed_from "$new" || renamed_to "$new" >/dev/null; then
    printf 'User: %s, User: %s, Update Failed: Entity already exists.\n' "$old" "$new" 1>&2; exit 50
  fi
  case "${new#*@}" in
    example.com|example.net|alias.example.net) ;;
    *) printf 'User: %s, User: %s, Update Failed: Domain not found.\n' "$old" "$new" 1>&2; exit 50 ;;
  esac
  [ -z "${GAM_MOCK_STATE:-}" ] || printf '%s\t%s\n' "$old" "$new" >> "$GAM_MOCK_STATE/renamed.tsv"
  echo "User: $old, Updated"
  exit 0
fi
# `gam delete group <GroupEntity> noactionifalias` (roadmap 5.1; doDeleteGroups, verifyGroupPrimaryEmail at the 7.52.05
# tag). Only the app's shape: one address, the flag after it. GAM splits the entity on commas and spaces and acts on each,
# so the mock refuses either rather than delete one. noactionifalias reads the group first: everyone@ is all hands'
# alias (made up), "Not Performed" (51), nothing deleted; an address that is no group is entityUnknownWarning (56). Under
# GAM_MOCK_STATE a deleted group stays gone: groups_deleted lists it. Wording approximate.
if [ "${1:-}" = "delete" ] && { [ "${2:-}" = "group" ] || [ "${2:-}" = "groups" ]; }; then
  { [ $# -eq 4 ] && [ "$4" = noactionifalias ]; } || not_modelled "delete group other than <group> noactionifalias"
  case "$3" in *,*|*" "*|"") not_modelled "delete group with a list of groups" ;; esac
  group=$(lower "$3")
  if [ "$group" = everyone@example.com ]; then
    printf 'Group: %s, Delete Not Performed: Not a primary email address\n' "$group" 1>&2; exit 51
  fi
  if ! is_group "$group" || { [ -n "${GAM_MOCK_STATE:-}" ] && grep -qxF -- "$group" "$GAM_MOCK_STATE/groups_deleted" 2>/dev/null; }; then
    does_not_exist "Group" "$group"
  fi
  [ -z "${GAM_MOCK_STATE:-}" ] || printf '%s\n' "$group" >> "$GAM_MOCK_STATE/groups_deleted"
  echo "Group: $group, Deleted"
  exit 0
fi

# `gam update user <email> <UserAttribute>*` -> organization / suspended / password random.
if [ "${1:-}" = "update" ] && [ "${2:-}" = "user" ]; then
  [ -n "${3:-}" ] || missing_arg "UserItem"
  user="$3"; shift 3
  check_user_attrs "$@"
  check_user "$user"
  echo "User: $user, Updated"
  exit 0
fi

# `gam delete user <UserItem> [noactionifalias]` / `gam undelete user <UserItem> [ou|org|orgunit <path>]`
if [ "${1:-}" = "delete" ] && [ "${2:-}" = "user" ]; then
  [ -n "${3:-}" ] || missing_arg "UserItem"
  case "${4:-}" in ""|noactionifalias) ;; *) invalid_arg "$4" ;; esac
  [ $# -le 4 ] || invalid_arg "$5"
  check_user "$3"
  # deleteUsers: the API's conditionNotMet for an account on hold, entityActionFailedWarning, ACTION_FAILED_RC, Msg.CAN_NOT_DELETE_USER_WITH_VAULT_HOLD.
  a=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]')
  if grep -qi "^$a," "$GAM_MOCK_FIXTURES/vault_holds.csv" || { [ -n "${GAM_MOCK_STATE:-}" ] && grep -qi "^$a," "$GAM_MOCK_STATE/vault_holds.csv" 2>/dev/null; }; then
    printf 'User: %s, Delete Failed: Precondition check failed: The user may be (or have recently been) on Google Vault Hold and thus not eligible for deletion.\n' "$3" 1>&2
    exit 50
  fi
  echo "User: $3, Deleted"
  exit 0
fi
if [ "${1:-}" = "undelete" ] && [ "${2:-}" = "user" ]; then
  [ -n "${3:-}" ] || missing_arg "UserItem"
  if [ $# -gt 3 ]; then
    case "$4" in ou|org|orgunit) [ -n "${5:-}" ] || missing_arg "OrgUnitPath" ;; *) invalid_arg "$4" ;; esac
    [ $# -le 5 ] || invalid_arg "$6"
  fi
  check_exists "User" "$3"
  echo "User: $3, Undeleted"
  exit 0
fi

# `gam user <email> signout` (8994). SIGNOUTFAIL: Google refuses users.signOut the way a missing
# admin.directory.user.security scope does — GAM's entityActionFailedWarning, ACTION_FAILED_RC.
signout_refused() {
  printf 'User: %s, Sign Out Failed: Not Authorized to access this resource/api\n' "$1" 1>&2
  exit 50
}
if [ "${1:-}" = "user" ] && [ "${3:-}" = "signout" ]; then
  [ $# -eq 3 ] || invalid_arg "$4"
  check_user "$2"
  case "$2" in *SIGNOUTFAIL*) signout_refused "$2" ;; esac
  echo "User: $2, Signed Out"
  exit 0
fi

# `gam user <email> deprovision|deprov [popimap] [signout] [turnoff2sv]` (7926): GAM's parser takes the
# three words in any order. Per user it deletes the app passwords, invalidates the backup codes and
# deletes the OAuth tokens, then (options) turns off 2SV, signs out, disables POP/IMAP. A failure is
# reported against the user and stops that user's remaining parts (deprovisionUser, read statically).
# The stdout wording is GAM's shape from its source conventions, not captured from a tenant, and nothing
# parses it. Before each part GAM says on stderr what it is getting (gam/__init__.py:74192, :74213, :74232; one
# user, so no counter). A suspended user's backup codes aren't touched (checkUserSuspended, :74188,
# :74220-74229): when they have codes, "Not Deprovisioned" with GAM's reason (glmsgs
# IS_SUSPENDED_NO_BACKUPCODES, read from the build) and ACTION_NOT_PERFORMED_RC (51) once the other parts have
# run; without codes nothing is said and it exits 0. Everyone has codes here (`show backupcodes`), except an
# account marked $GAM_MOCK_STATE/nobackupcodes/<user>.
if [ "${1:-}" = "user" ] && { [ "${3:-}" = "deprovision" ] || [ "${3:-}" = "deprov" ]; }; then
  user="$2"; signout=""; shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      popimap|turnoff2sv) ;;
      signout) signout=1 ;;
      *) invalid_arg "$1" ;;
    esac
    shift
  done
  check_user "$user"
  printf 'Getting Application Specific Password IDs for %s\n' "$user" 1>&2
  echo "User: $user, Application Specific Passwords: 0"
  printf 'Getting Backup Verification Codes for %s\n' "$user" 1>&2
  rc=0
  if grep -F "\"primaryEmail\": \"$(lower "$user")\"" "$GAM_MOCK_FIXTURES/print_users.json" | grep -qF '"suspended": true' \
     && ! { [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nobackupcodes/$(lower "$user")" ]; }; then
    printf 'User: %s, Backup Verification Codes Not Deprovisioned: User is suspended. You must unsuspend to process backupcodes\n' "$user" 1>&2
    rc=51
  else
    echo "User: $user, Backup Verification Codes, Invalidated"
  fi
  printf 'Getting Access Tokens for %s\n' "$user" 1>&2
  echo "User: $user, Access Tokens: 0"
  if [ -n "$signout" ]; then
    case "$user" in *SIGNOUTFAIL*) signout_refused "$user" ;; esac
    echo "User: $user, Signed Out"
  fi
  echo "User: $user, Deprovisioned"
  exit $rc
fi

# `gam user <email> signature <String> [html [<Boolean>]] [replyto <addr>] [default] [treatasalias <B>]
#  [name <String>] [primary]` — the signature text is required (an empty string clears it).
# A body GAM reads as a keyword: getStringOrFile (gam/__init__.py:1896-1899) normalizes the word after
# `signature` as checkArgumentPresent does (:892, strip, lower, `_` removed) and, when it names one of
# SORF_FILE_ARGUMENTS, reads the next argument (`html`) as that file or document instead of taking the
# word as the signature. Each fails before any user is touched, as it fails in the parse (wording
# approximate for the documents): readFile (:3054-3068) can't open `html` (FILE_ERROR_RC); gdoc and ghtml
# take `html` as the owner and then want a file (getGDocData :3134-3135); gcsdoc and gcshtml want a
# storage object name. Here the strip is ASCII whitespace only; the app refuses each such body itself.
gam_choice() {  # <argument>: checkArgumentPresent's normalization
  c=$1
  while :; do case "$c" in [[:space:]]*) c=${c#?} ;; *) break ;; esac; done
  while :; do case "$c" in *[[:space:]]) c=${c%?} ;; *) break ;; esac; done
  printf '%s' "$c" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C tr -d '_'
}
# The body as GAM stores it: _processSignature (gam/__init__.py:78601-78608) removes every CR, turns each
# backslash-n pair into `<br/>`, and without html each line break too.
gam_stored_signature() {  # <body> <html: 1 or 0>
  printf '%s.' "$1" | LC_ALL=C tr -d '\r' | LC_ALL=C sed 's/\\n/<br\/>/g' \
    | if [ "$2" = 1 ]; then cat; else awk 'BEGIN { ORS = "" } NR > 1 { print "<br/>" } { print }'; fi
}
# `gam user <email> signature <String> [html [<Boolean>]] [replyto <addr>] [default] [treatasalias <B>]
#  [name <String>] [primary]` — the signature text is required (an empty string clears it). For an address
# that isn't a user, GAM's token request fails as it does for any per-user write (the live provisioning
# refusal's shape, with the token endpoint's words); with Gmail off, the service refusal. With
# GAM_MOCK_STATE the body is kept in the form GAM stored it, and `show signature` prints it.
if [ "${1:-}" = "user" ] && { [ "${3:-}" = "signature" ] || [ "${3:-}" = "sig" ]; }; then
  [ $# -ge 4 ] || missing_arg "String"
  user="$2"; body="$4"
  case "$(gam_choice "$body")" in
    file|htmlfile|textfile)
      [ -n "${5:-}" ] || missing_arg "FileName"
      printf 'ERROR: Unable to read File: %s, [Errno 2] No such file or directory: '"'"'%s'"'"'\n' "$5" "$5" 1>&2
      exit 6 ;;
    gdoc|ghtml) [ -n "${5:-}" ] || missing_arg "EmailAddress"; missing_arg "DriveFileEntity" ;;
    gcsdoc|gcshtml) [ -n "${5:-}" ] || missing_arg "StorageBucketObjectName"; invalid_arg "Expected <StorageBucketObjectName>" ;;
  esac
  shift 4; html=0
  while [ $# -gt 0 ]; do
    case "$1" in
      html) html=1; shift; if is_bool "${1:-}"; then case "$1" in false|off|no|disabled|0) html=0 ;; esac; shift; fi ;;
      default|primary) shift ;;
      replyto|name) need_value $# "String"; shift 2 ;;
      treatasalias) need_value $# "Boolean"; need_bool "$2"; shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  if ! known_user "$user"; then
    printf 'User: %s, User Set Failed: invalid_grant: Invalid email or User ID\n' "$user" 1>&2; exit 50
  fi
  if still_provisioning "$user"; then not_ready_token "$user" "User Set"; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 1
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/signature"
    stored=$(gam_stored_signature "$body" "$html"); stored=${stored%.}
    printf '%s' "$stored" > "$GAM_MOCK_STATE/signature/$user"
  fi
  # setSignature → _processSendAs → entityActionPerformed([USER, user, SIGNATURE, user]) with Act.SET (glentity, glaction at the
  # 7.52.05 tag): "Signature" and "Set". It once said "SendAs Address: <…>, Updated", copied from GamGUI's mock, which no GAM
  # prints; nothing read it until the fast path (roadmap 5.4) did.
  echo "User: $user, Signature: $user, Set"
  exit 0
fi

# `gam user <email> add|create|delete delegate|delegates [convertalias] <UserEntity>`
if [ "${1:-}" = "user" ] && { [ "${4:-}" = "delegate" ] || [ "${4:-}" = "delegates" ]; }; then
  if is_quiet "$(lower "$2")"; then exit 0; fi
  case "${3:-}" in
    add|create) verb="Add" ;;
    delete) verb="Delete" ;;
    *) echo "ERROR: mock: unhandled argv: $*" 1>&2; exit 2 ;;
  esac
  n=5
  if [ "${5:-}" = "convertalias" ]; then n=6; fi
  eval "delegate=\${$n:-}"
  [ -n "$delegate" ] || missing_arg "UserEntity"
  if [ $# -gt $n ]; then eval "invalid_arg \"\${$((n + 1))}\""; fi
  case "$delegate" in
    *missing*|*nonexistent*)
      printf 'User: %s, Delegate: %s, %s Failed: Does not exist\n' "$2" "$delegate" "$verb" 1>&2; exit 50 ;;
  esac
  # A delegate the user doesn't have: Gmail's delete is notFound, reported against the pair (processDelegates,
  # entityActionFailedWarning, ACTION_FAILED_RC; the API's words approximate). Until 2026-10-19 any removal passed.
  if [ "$verb" = "Delete" ] && ! has_delegate "$2" "$delegate"; then
    printf 'User: %s, Delegate: %s, Delete Failed: Not Found\n' "$2" "$delegate" 1>&2; exit 50
  fi
  # A delegate the user already has: GAM's processDelegates catches Gmail's alreadyExists and reports it
  # against the pair (entityActionFailedWarning, ACTION_FAILED_RC; read from the vendored build; Google's
  # wording approximate). *exists* is the trigger; a delegate the user has (delegates_of) fails the same way.
  if [ "$verb" = "Add" ]; then
    case "$delegate" in *exists*) already=1 ;; *) already="" ;; esac
    if has_delegate "$2" "$delegate"; then already=1; fi
    if [ -n "$already" ]; then
      printf 'User: %s, Delegate: %s, Add Failed: Delegate already exists.\n' "$2" "$delegate" 1>&2; exit 50
    fi
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then   # keep the list the way Gmail does, for the next print delegates
    ddir="$GAM_MOCK_STATE/delegates"; mkdir -p "$ddir"
    [ -f "$ddir/$2" ] || canned_delegates "$2" > "$ddir/$2"
    if [ "$verb" = "Add" ]; then
      printf '%s\n' "$delegate" >> "$ddir/$2"
    else
      grep -vixF -- "$delegate" "$ddir/$2" > "$ddir/$2.new" || true
      mv "$ddir/$2.new" "$ddir/$2"
    fi
  fi
  echo "User: $2, Delegate: $delegate, ${verb}ed"
  exit 0
fi

# `gam user <email> vacation [<Boolean>] [subject <S>] [message <S>] [html [<B>]] [contactsonly [<B>]]
#  [domainonly [<B>]] [start|startdate <Date>|Started] [end|enddate <Date>|NotSpecified]`
# GAM (setVacation, read from the vendored build) does NOT replace the settings: it reads them
# (getVacation), overwrites only the fields the command names and writes the result back — a flag or
# date left out keeps its old value. With GAM_MOCK_STATE the mock keeps them the same way.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "vacation" ]; then
  if is_quiet "$(lower "$2")"; then exit 0; fi
  user="$2"; shift 3
  v_on=""; v_co=""; v_do=""; v_start=""; v_end=""; v_subject=""; v_message=""; has_subject=""; has_message=""
  if is_bool "${1:-}"; then v_on="$(bool_word "$1")"; shift; fi
  while [ $# -gt 0 ]; do
    case "$1" in
      subject) need_value $# "String"; v_subject="$2"; has_subject=1; shift 2 ;;
      message|textmessage|htmlmessage) need_value $# "String"; v_message="$2"; has_message=1; shift 2 ;;
      html) shift; if is_bool "${1:-}"; then shift; fi ;;
      contactsonly) shift; v_co=True; if is_bool "${1:-}"; then v_co="$(bool_word "$1")"; shift; fi ;;
      domainonly) shift; v_do=True; if is_bool "${1:-}"; then v_do="$(bool_word "$1")"; shift; fi ;;
      start|startdate) need_value $# "Date"; [ "$2" = "Started" ] || need_date "$2"; v_start="$2"; shift 2 ;;
      end|enddate) need_value $# "Date"; [ "$2" = "NotSpecified" ] || need_date "$2"; v_end="$2"; shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  check_exists "User" "$user"
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    vdir="$GAM_MOCK_STATE/vacation/$user"; mkdir -p "$vdir"
    [ -z "$v_on" ] || printf '%s' "$v_on" > "$vdir/enabled"
    [ -z "$v_co" ] || printf '%s' "$v_co" > "$vdir/contactsonly"
    [ -z "$v_do" ] || printf '%s' "$v_do" > "$vdir/domainonly"
    [ -z "$has_subject" ] || printf '%s' "$v_subject" > "$vdir/subject"
    [ -z "$has_message" ] || printf '%s' "$v_message" > "$vdir/message"
    case "$v_start" in "") ;; Started) rm -f "$vdir/start" ;; *) printf '%s' "$v_start" > "$vdir/start" ;; esac
    case "$v_end" in "") ;; NotSpecified) rm -f "$vdir/end" ;; *) printf '%s' "$v_end" > "$vdir/end" ;; esac
  fi
  echo "User: $user, Vacation: Updated"
  exit 0
fi

# `gam user <email> add|create forwardingaddress|forwardingaddresses <EmailAddressEntity>`
if [ "${1:-}" = "user" ] && { [ "${3:-}" = "add" ] || [ "${3:-}" = "create" ]; } \
    && { [ "${4:-}" = "forwardingaddress" ] || [ "${4:-}" = "forwardingaddresses" ]; }; then
  [ -n "${5:-}" ] || missing_arg "EmailAddressEntity"
  [ $# -eq 5 ] || invalid_arg "$6"
  echo "User: $2, Forwarding Address: $5, Added"
  exit 0
fi

# `gam user <email> forward <FalseValues>` / `forward <TrueValues> <action> <EmailAddress>` (8025-8026). GAM's
# setForward (7.48.26): getBoolean first, then per user a token (not_a_user, "Set Failed") and one Gmail settings
# call, Gmail off its userGmailServiceNotEnabledWarning (exit 73); printed as _showForward prints what Gmail returns.
# Stricter than GAM, never looser: GAM strips the Boolean, ignores a word after `off`, and takes `on`'s action and address in any order
# and case (so a bad action is the mock's own invalid choice; GAM reads a lone word as the address).
if [ "${1:-}" = "user" ] && [ "${3:-}" = "forward" ]; then
  if is_quiet "$(lower "$2")"; then exit 0; fi
  user=$2
  [ $# -ge 4 ] || missing_arg "true|false"
  boolean=$(printf '%s' "$4" | tr '[:upper:]' '[:lower:]')
  case "$boolean" in
    false|off|no|disabled|0) [ $# -eq 4 ] || invalid_arg "$5"; shown="Forward Enabled: False" ;;
    true|on|yes|enabled|1)
      actions="archive|delete|keep|leaveininbox|markread|trash"  # formatChoiceList sorts more than five
      case "${5:-}" in
        keep|leaveininbox) disposition=leaveInInbox ;;
        archive) disposition=archive ;;
        delete|trash) disposition=trash ;;
        markread) disposition=markRead ;;
        "") missing_arg "$actions" ;;
        *) invalid_choice "$5" "$actions" ;;
      esac
      [ -n "${6:-}" ] || missing_arg "EmailAddress"
      [ $# -eq 6 ] || invalid_arg "$7"
      shown="Forward Enabled: True, Forwarding Address: $6, Action: $disposition" ;;
    *) invalid_choice "$boolean" "true|false" ;;
  esac
  known_user "$user" || not_a_user "$user" Set
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 73
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then   # what `print forward` reads next
    mkdir -p "$GAM_MOCK_STATE/forward"
    case "$shown" in *True*) printf 'True,%s,%s' "$6" "$disposition" ;; *) printf 'False,,' ;; esac > "$GAM_MOCK_STATE/forward/$(lower "$user")"
  fi
  echo "User: $user, $shown"
  exit 0
fi

# `gam user <email> imap|imap4 <Boolean> [noautoexpunge] [expungebehavior archive|deleteforever|trash]
#  [maxfoldersize 0|1000|2000|5000|10000]` (8399) / `pop|pop3 <Boolean> [for allmail|newmail|mailfromnowon|fromnowon]
#  [action keep|leaveininbox|archive|delete|trash|markread]` (8405). GAM's setImap and setPop (7.48.26): the options
# first, then per user a token (not_a_user, "Set Failed") and one Gmail settings call, Gmail off its
# userGmailServiceNotEnabledWarning (exit 73); printed as _showImap and _showPop print the settings Gmail returns.
if [ "${1:-}" = "user" ] && case "${3:-}" in imap|imap4|pop|pop3) true ;; *) false ;; esac; then
  if is_quiet "$(lower "$2")"; then exit 0; fi
  user=$2; setting=$3
  [ $# -ge 4 ] || missing_arg "true|false"
  boolean=$(printf '%s' "$4" | tr '[:upper:]' '[:lower:]')
  case "$boolean" in
    true|on|yes|enabled|1) enabled=True ;;
    false|off|no|disabled|0) enabled=False ;;
    *) invalid_choice "$boolean" "true|false" ;;
  esac
  # _popDefaults: `disabled` when off; `for` overwrites it, so `pop off for allmail` turns POP on, as in GAM.
  expunge=True; behavior=archive; size=0; disposition=leaveInInbox
  if [ "$enabled" = True ]; then window=allMail; else window=disabled; fi
  case "$setting" in imap*) kind=imap ;; *) kind=pop ;; esac
  shift 4
  while [ $# -gt 0 ]; do
    # Exact patterns: a glob here would let `x:noautoexpunge` through.
    case "$kind:$1" in
      imap:noautoexpunge) expunge=False; shift ;;
      imap:expungebehavior)
        [ $# -ge 2 ] || missing_arg "archive|deleteforever|trash"
        case "$2" in archive|trash) behavior=$2 ;; deleteforever) behavior=deleteForever ;;
          *) invalid_choice "$2" "archive|deleteforever|trash" ;; esac
        shift 2 ;;
      imap:maxfoldersize)
        [ $# -ge 2 ] || missing_arg "0|1000|2000|5000|10000"
        case "$2" in 0|1000|2000|5000|10000) size=$2 ;; *) invalid_choice "$2" "0|1000|2000|5000|10000" ;; esac
        shift 2 ;;
      pop:for)
        [ $# -ge 2 ] || missing_arg "allmail|fromnowon|mailfromnowon|newmail"
        case "$2" in allmail) window=allMail ;; fromnowon|mailfromnowon|newmail) window=fromNowOn ;;
          *) invalid_choice "$2" "allmail|fromnowon|mailfromnowon|newmail" ;; esac
        shift 2 ;;
      pop:action)
        [ $# -ge 2 ] || missing_arg "archive|delete|keep|leaveininbox|markread|trash"
        case "$2" in archive) disposition=archive ;; delete|trash) disposition=trash ;; keep|leaveininbox) disposition=leaveInInbox ;;
          markread) disposition=markRead ;; *) invalid_choice "$2" "archive|delete|keep|leaveininbox|markread|trash" ;; esac
        shift 2 ;;
      pop:confirm) shift ;;
      *) invalid_arg "$1" ;;
    esac
  done
  known_user "$user" || not_a_user "$user" Set
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -e "$GAM_MOCK_STATE/nogmail/$user" ]; then
    printf 'User: %s, Gmail Service/App not enabled\n' "$user" 1>&2; exit 73
  fi
  case "$kind" in
    imap) echo "User: $user, IMAP Enabled: $enabled, autoExpunge: $expunge, expungeBehavior: $behavior, maxFolderSize: $size" ;;
    *) if [ "$window" != disabled ]; then echo "User: $user, POP Enabled: True, For: $window, Action: $disposition"
       else echo "User: $user, POP Enabled: False"; fi ;;
  esac
  exit 0
fi

# `gam create|add alias|aliases <EmailAddressEntity> user|group|target <UniqueID>|<EmailAddress>
#  [verifynotinvitable]` / `gam delete alias|aliases [user|group|target] <EmailAddressEntity>`
if { [ "${1:-}" = "create" ] || [ "${1:-}" = "add" ]; } && { [ "${2:-}" = "alias" ] || [ "${2:-}" = "aliases" ]; }; then
  [ -n "${3:-}" ] || missing_arg "EmailAddressEntity"
  case "${4:-}" in
    user|group|target) ;;
    "") missing_arg "user|group|target" ;;
    *) invalid_choice "$4" "user|group|target" ;;
  esac
  [ -n "${5:-}" ] || missing_arg "EmailAddress"
  case "${6:-}" in ""|verifynotinvitable) ;; *) invalid_arg "$6" ;; esac
  [ $# -le 6 ] || invalid_arg "$7"
  case "$3" in *exists*) echo "ERROR: 409: Entity already exists - duplicate: $3" 1>&2; exit 1 ;; esac
  check_exists "User" "$5"
  echo "User: $5, Alias: $3, Added"
  exit 0
fi
if [ "${1:-}" = "delete" ] && { [ "${2:-}" = "alias" ] || [ "${2:-}" = "aliases" ]; }; then
  alias="${3:-}"
  case "$alias" in user|group|target) alias="${4:-}"; n=4 ;; *) n=3 ;; esac
  [ -n "$alias" ] || missing_arg "EmailAddressEntity"
  if [ $# -gt $n ]; then eval "invalid_arg \"\${$((n + 1))}\""; fi
  check_exists "Alias" "$alias"
  echo "Alias: $alias, Deleted"
  exit 0
fi

# `gam create|add group <EmailAddress> <GroupAttribute>*` (GamGUI sends name/description only).
if { [ "${1:-}" = "create" ] || [ "${1:-}" = "add" ]; } && [ "${2:-}" = "group" ]; then
  [ -n "${3:-}" ] || missing_arg "EmailAddress"
  group="$3"; shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      name|description) need_value $# "String"; shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  case "$group" in *exists*) echo "ERROR: 409: Entity already exists - duplicate: $group" 1>&2; exit 1 ;; esac
  echo "Group: $group, Added"
  exit 0
fi

# `gam update group <group> add|create [<GroupRole>] <member>` / `delete|remove [<GroupRole>] <member>`
# (grammar 3941, 3947), as doUpdateGroups (gam/__init__.py:35000, read at 7.48.22) runs them. Only the shape
# the app sends: one group and one member, though GAM reads each as a list (`<GroupEntity>`,
# `<UserTypeEntity>`), and none of the option words. Anything else is refused, not answered in a guessed
# shape; so is a group added to itself (Google's cycle refusal isn't modelled).
#   - checkGroupExists runs first: an address that isn't one of the tenant's groups, a person's included, is
#     entityUnknownWarning's "Group: <g>, Does not exist" (GAM lowercases it), ENTITY_DOES_NOT_EXIST_RC.
#   - One member is under GAM's batch_size (50), so it is one API call, and a failure is _showFailure with
#     Google's words: "Group: g, Member: m, Role: R, Add|Remove Failed: <why>", ACTION_FAILED_RC. The role
#     shown is the one asked for (MEMBER when none is). The address compares case-insensitively.
#     Approximate, Google's text not captured from a tenant:
#       add, already a member in any role: "Member already exists." (its 409 duplicate);
#       add, an address in one of the tenant's domains that is no user or group: "Does not exist" (a 404 on
#         memberKey, which GAM maps to memberNotFound and its own words);
#       add, an address Google can't read: "Invalid Input: memberKey" (one outside a plain address's
#         characters stands for it);
#       remove, not a member: "Does not exist".
#   - An address outside the tenant's domains is added: an admin may add an external member whatever the
#     group allows (GAM's `verifyallowexternal` exists to find them). GAM shows it with no status.
#   - Not modelled: an alias (Google adds the account it belongs to), the role's other spellings.
if [ "${1:-}" = "update" ] && { [ "${2:-}" = "group" ] || [ "${2:-}" = "groups" ]; }; then
  [ $# -ge 3 ] || missing_arg "GroupEntity"
  [ -n "$3" ] || empty_arg "GroupEntity"
  case "$3" in *,*) not_modelled "update group with a list of groups" ;; esac
  case "${4:-}" in
    add|create) act=Add; done_word=Added ;;
    delete|remove) act=Remove; done_word=Removed ;;
    *) not_modelled "update group ${4:-}" ;;
  esac
  group=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]')
  shift 4
  role=MEMBER
  case "$(gam_choice "${1:-}")" in
    owner) role=OWNER; shift ;;
    manager) role=MANAGER; shift ;;
    member) role=MEMBER; shift ;;
  esac
  [ $# -ge 1 ] || missing_arg "UserTypeEntity"
  case "$1" in
    usersonly|groupsonly|notsuspended|suspended|notarchived|archived|delivery|preview|actioncsv)
      not_modelled "update group with $1" ;;
  esac
  [ $# -eq 1 ] || invalid_arg "$2"
  [ -n "$1" ] || empty_arg "UserTypeEntity"
  case "$1" in
    *,*) not_modelled "update group with a list of members" ;;
    *@*) ;;
    *) not_modelled "update group with a member that isn't an address" ;;
  esac
  member=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  [ "$member" != "$group" ] || not_modelled "a group added to itself"
  is_group "$group" || does_not_exist "Group" "$group"
  member_failed() {  # <why>
    printf '  Group: %s, Member: %s, Role: %s, %s Failed: %s\n' "$group" "$member" "$role" "$act" "$1" 1>&2
    exit 50
  }
  echo "Group: $group, $act 1 $(printf '%s' "$role" | cut -c1)$(printf '%s' "$role" | cut -c2- | tr '[:upper:]' '[:lower:]')"
  current=$(member_record "$group" "$member")
  if [ "$act" = Add ]; then
    [ -z "$current" ] || member_failed "Member already exists."
    local_part=${member%%@*}; domain=${member#*@}
    case "$local_part" in ""|*[!a-z0-9._%+\'-]*) member_failed "Invalid Input: memberKey" ;; esac
    case "$domain" in ""|*[!a-z0-9.-]*) member_failed "Invalid Input: memberKey" ;; esac
    if is_group "$member"; then
      type=GROUP; status=ACTIVE
    elif known_user "$member"; then
      type=USER; status=ACTIVE
      if grep -F "\"primaryEmail\": \"$member\"" "$GAM_MOCK_FIXTURES/print_users.json" | grep -qF '"suspended": true'; then
        status=SUSPENDED
      fi
    elif tenant_domain "$domain"; then
      member_failed "Does not exist"
    else
      type=USER; status=""
    fi
    # The member's ID as the data set has it, else one made from the address (the app never reads it).
    id=$(grep -F "\"email\": \"$member\", " "$GAM_MOCK_FIXTURES/group_members.json" | head -n 1 | sed -n 's/.*"id": "\([^"]*\)".*/\1/p')
    [ -n "$id" ] || id="mock-$(printf '%s' "$member" | cksum | cut -d ' ' -f 1)"
    record=$(printf '{"email": "%s", "group": "%s", "id": "%s", "role": "%s", "status": "%s", "type": "%s"}' \
      "$member" "$group" "$id" "$role" "$status" "$type")
  else
    [ -n "$current" ] || member_failed "Does not exist"
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/groups"
    kept="$GAM_MOCK_STATE/groups/.$group.$$"
    if [ "$act" = Add ]; then
      { members_of "$group"; printf '%s\n' "$record"; } > "$kept"
    else
      { members_of "$group" | grep -vF "\"email\": \"$member\", " || true; } > "$kept"
    fi
    mv "$kept" "$GAM_MOCK_STATE/groups/$group"
  fi
  printf '  Group: %s, Member: %s, %s: Role: %s\n' "$group" "$member" "$done_word" "$role"
  exit 0
fi

# A calendar's rules change as Google changes them, in GAM's words (docs/domains/calendars.md, F4-F6; read from
# the vendored 7.48.22 build, Google's own refusals approximate). The scope is GAM's <CalendarACLScopeEntity>,
# read with getEntityList (:7338-7342): split at commas and whitespace into rules, a selector word wanting a
# file. Each rule ID is normalized as normalizeRuleId does (:40654-40664): a bare address or name is
# `user:<address>`, lowercased, a bare name given the domain; `domain` is `domain:<domain>`; `user:`/`group:`
# addresses lowercased; anything else as given. The role is CALENDAR_ACL_ROLES_MAP's (:41596-41605). With
# GAM_MOCK_STATE the rules are kept in $GAM_MOCK_STATE/acls/<calendar>, seeded from the data file, and
# every print reads them there; an add of a scope that has a rule replaces it, as Google's insert does.
# Google refuses the account GAM acts as (calendar_actor) any change to its own access. A failure is said
# against its rule and the next rule still runs (_createCalendarACLs, _updateDeleteCalendarACLs).
mock_admin() {  # the account the materialized oauth2.txt signs in as, or nothing
  sed -n 's/.*"email": *"\([^"]*\)".*/\1/p' "$GAMCFGDIR/oauth2.txt" | head -n 1 | tr '[:upper:]' '[:lower:]'
}
mock_domain() { a=$(mock_admin); [ -n "$a" ] && printf '%s' "${a#*@}" || printf 'example.com'; }
calendar_actor() {  # <calendar key>: who GAM acts as (validateCalendar, :41574-41579)
  case "$1" in *.calendar.google.com) mock_admin ;; *) printf '%s' "$1" ;; esac
}
rule_id() {  # <scope word>: normalizeRuleId
  case "$1" in
    default|default:) printf 'default' ;;
    domain|domain:) printf 'domain:%s' "$(mock_domain)" ;;
    user:?*|group:?*)
      who=$(lower "${1#*:}")
      case "$who" in *@*) ;; *) who="$who@$(mock_domain)" ;; esac
      printf '%s:%s' "${1%%:*}" "$who" ;;
    *:*) printf '%s' "$1" ;;
    *@*) printf 'user:%s' "$(lower "$1")" ;;
    *) printf 'user:%s@%s' "$(lower "$1")" "$(mock_domain)" ;;
  esac
}
api_role() {  # <CalendarACLRole>: as Google stores it
  case "$1" in
    editor) echo writer ;;
    freebusy|freebusyreader) echo freeBusyReader ;;
    writerwithoutprivateaccess) echo writerWithoutPrivateAccess ;;
    *) echo "$1" ;;
  esac
}
rule_json() {  # <rule id> <api role>: the rule as GAM prints it, keys sorted
  case "$1" in
    default) printf '{"id": "default", "role": "%s", "scope": {"type": "default"}}' "$2" ;;
    user:*|group:*|domain:*) printf '{"id": "%s", "role": "%s", "scope": {"type": "%s", "value": "%s"}}' "$1" "$2" "${1%%:*}" "${1#*:}" ;;
    *) not_modelled "a calendar rule like $1" ;;
  esac
}
# The rule edits for one calendar: <op add|delete> <cal as given> <calendar key> <entity label> <role|-> <scope entity>
calendar_acl_change() {
  op=$1; cal=$2; key=$3; label=$4; role=$5; entity=$6
  case "$(lower "$entity")" in file|csvfile|csvkmd|csvdata|datafile|csvdatafile) missing_arg "FileName" ;; esac
  case "$entity" in *'"'*|*\\*) not_modelled "a calendar scope holding a quote or a backslash" ;; esac
  file=$(acl_file "$key")
  if [ -z "$file" ]; then
    printf '%s: %s, %s Failed: Not Found\n' "$label" "$cal" "$([ "$op" = add ] && echo Add || echo Delete)" 1>&2
    exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/acls"
    [ -f "$GAM_MOCK_STATE/acls/$key" ] || cp "$file" "$GAM_MOCK_STATE/acls/$key"
    file="$GAM_MOCK_STATE/acls/$key"
  fi
  actor=$(calendar_actor "$key")
  failed=""
  set -f
  for word in $(printf '%s' "$entity" | tr ',' ' '); do
    id=$(rule_id "$word")
    case "$id" in default|user:?*|group:?*|domain:?*) ;; *) not_modelled "a calendar rule like $id" ;; esac
    if [ "$op" = add ]; then
      api=$(api_role "$role"); shown="(Scope: $id, Role: $api)"; act="Add"
    else
      shown="(Scope: $id)"; act="Delete"
      [ "$role" = "-" ] || shown="(Scope: $id, Role: $(api_role "$role"))"
    fi
    if [ -n "$actor" ] && [ "$id" = "user:$actor" ]; then
      printf 'Calendar: %s, Calendar ACL: %s, %s Failed: Cannot change your own access level.\n' "$cal" "$shown" "$act" 1>&2
      failed=1; continue
    fi
    has=""; grep -qF "{\"id\": \"$id\", " "$file" && has=1
    if [ "$op" = delete ] && [ -z "$has" ]; then
      printf 'Calendar: %s, Calendar ACL: %s, Delete Failed: Not Found\n' "$cal" "$shown" 1>&2
      failed=1; continue
    fi
    if [ -n "${GAM_MOCK_STATE:-}" ]; then
      if [ "$op" = add ]; then
        line=$(rule_json "$id" "$api")
        if [ -n "$has" ]; then   # replaced where it stands
          awk -v id="{\"id\": \"$id\", " -v line="$line" 'index($0, id) == 1 { print line; next } { print }' "$file" > "$file.new"
        else
          { cat "$file"; printf '%s\n' "$line"; } > "$file.new"
        fi
      else
        grep -vF "{\"id\": \"$id\", " "$file" > "$file.new" || true
      fi
      mv "$file.new" "$file"
    fi
    printf 'Calendar: %s, Calendar ACL: %s, %sed\n' "$cal" "$shown" "$([ "$op" = add ] && echo Add || echo Delet)"
  done
  set +f
  [ -z "$failed" ] || exit 50
  exit 0
}

# `gam user <email> add|create calendaracls primary <CalendarACLRole> <scope> [sendnotifications <B>]` /
# `delete calendaracls primary [<CalendarACLRole>] <scope>`: the person's own primary calendar, GAM acting as
# them (createCalendarACLs, updateDeleteCalendarACLs, :55911-55935). Only `primary` is modelled, the calendar
# the app changes; a person who isn't a user fails as any per-user call does, and Calendar off exits 73.
if [ "${1:-}" = "user" ] && [ "${4:-}" = "calendaracls" ]; then
  user=$(lower "$2"); op="${3:-}"
  [ -n "${5:-}" ] || missing_arg "UserCalendarEntity"
  [ "$5" = "primary" ] || not_modelled "calendaracls of a calendar but primary"
  shift 5
  case "$op" in
    add|create)
      need_acl_role "${1:-}"
      [ -n "${2:-}" ] || missing_arg "CalendarACLScopeEntity"
      role="$1"; scope="$2"; shift 2
      acl_notify_tail "$@"; op=add ;;
    delete)
      role="-"
      if [ $# -eq 2 ]; then need_acl_role "$1"; role="$1"; shift; fi
      [ $# -ge 1 ] && [ -n "$1" ] || missing_arg "CalendarACLScopeEntity"
      [ $# -eq 1 ] || invalid_arg "$2"
      scope="$1" ;;
    *) echo "ERROR: mock: unhandled argv: $ARGS" 1>&2; exit 2 ;;
  esac
  check_exists "User" "$user"
  known_user "$user" || not_a_user "$user" "$([ "$op" = add ] && echo Add || echo Delete)"
  if calendar_off "$user"; then calendar_service_off "$user"; fi
  calendar_acl_change "$op" "$user" "$user" Calendar "$role" "$scope"
fi

# `gam calendars <id> add|create calendaracls <CalendarACLRole> <scope> [sendnotifications <B>]` /
# `gam calendars <id> delete calendaracls [<CalendarACLRole>] <scope>`: GamGUI's admin form (:41721-41775),
# GAM acting as calendar_actor. A calendar GAM can't get fails "Calendar: <id>, <Act> Failed: Not Found",
# exit 50 (validateCalendar, F4), not the old "Does not exist", 56.
if { [ "${1:-}" = "calendars" ] || [ "${1:-}" = "calendar" ]; } && { [ "${4:-}" = "calendaracls" ] || [ "${4:-}" = "acls" ]; }; then
  [ -n "${2:-}" ] || missing_arg "CalendarEntity"
  cal="$2"; key=$(calendar_key "$2"); op="${3:-}"; shift 4
  case "$op" in
    add|create)
      need_acl_role "${1:-}"
      [ -n "${2:-}" ] || missing_arg "CalendarACLScopeEntity"
      role="$1"; scope="$2"; shift 2
      acl_notify_tail "$@"; op=add ;;
    delete)
      role="-"
      if [ $# -eq 2 ]; then need_acl_role "$1"; role="$1"; shift; fi
      [ $# -ge 1 ] && [ -n "$1" ] || missing_arg "CalendarACLScopeEntity"
      [ $# -eq 1 ] || invalid_arg "$2"
      scope="$1" ;;
    *) echo "ERROR: mock: unhandled argv: $ARGS" 1>&2; exit 2 ;;
  esac
  calendar_acl_change "$op" "$cal" "$key" Calendar "$role" "$scope"
fi

# `gam all users delete calendaracls <UserCalendarEntity> [<CalendarACLRole>] <scope>` -> the offboarding
# sweep. Succeeds by default. OWNACL: the sweep also hits the departing user's OWN primary calendar and
# Google refuses to remove their owner ACL — the EXACT real stderr (leading spaces preserved), exit 50,
# which the connector tolerates. SWEEPFAIL: a real failure it must not tolerate. SWEEPBENIGN: a multi-user
# stderr (GAM's "Getting all/Got N" chatter, as in GamUpdate.txt, then one line per entity) where every
# line is tolerable; SWEEPMIXED: the same with one real per-user failure among them, exit 50 either way.
# SWEEPSLOW: a sweep still walking the domain when the runner's timeout fires (exec keeps the PID it kills).
if [ "${1:-}" = "all" ] && [ "${2:-}" = "users" ] && [ "${3:-}" = "delete" ] && [ "${4:-}" = "calendaracls" ]; then
  [ -n "${5:-}" ] || missing_arg "UserCalendarEntity"
  shift 5
  if [ $# -eq 2 ]; then need_acl_role "$1"; shift; fi
  [ $# -ge 1 ] && [ -n "$1" ] || missing_arg "CalendarACLScopeEntity"
  [ $# -eq 1 ] || invalid_arg "$2"
  scope="$1"
  case "$scope" in
    *SWEEPSLOW*) exec sleep 30 ;;
    *SWEEPCLEAN*)
      # A leaver suspended before offboarding is not among `all users`: no own calendar visited, exit 0.
      printf 'User: alice@example.com, Calendar: alice@example.com, Calendar ACL: (Scope: user:%s), Deleted\n' "$scope"
      exit 0 ;;
    *OWNACL*)
      printf '    Calendar: %s, Calendar ACL: (Scope: user:%s), Delete Failed: Cannot change your own access level.\n' "$scope" "$scope" 1>&2
      exit 50 ;;
    *SWEEPFAIL*)
      echo "ERROR: 403: Request had insufficient authentication scopes" 1>&2; exit 1 ;;
    *SWEEPBENIGN*|*SWEEPMIXED*)
      printf 'Getting all Users, may take some time on a large Google Workspace Account...\nGot 4 Users: alice@example.com - %s\n' "$scope" 1>&2
      echo "User: bob@example.com, Service not applicable/Does not exist" 1>&2
      # A user without Calendar: GAM's userCalServiceNotEnabledWarning (calendars.get primary →
      # notACalendarUser), SERVICE_NOT_APPLICABLE_RC — `all users` includes every active user.
      echo "User: dave@example.com, Calendar Service/App not enabled (3/4)" 1>&2
      case "$scope" in *SWEEPMIXED*)
        printf '    Calendar: carol@example.com, Calendar ACL: (Scope: user:%s), Delete Failed: Internal error encountered.\n' "$scope" 1>&2 ;;
      esac
      printf '    Calendar: %s, Calendar ACL: (Scope: user:%s), Delete Failed: Cannot change your own access level.\n' "$scope" "$scope" 1>&2
      exit 50 ;;
  esac
  # The default, as GAM walks `all users` (every active user; updateDeleteCalendarACLs, :55925-55935, and
  # _processCalendarACLs, :41681-41708 at 7.48.22): the progress lines; per user a header (with the count),
  # then their primary calendar's one rule, deleted where the user had shared with the leaver (the mock's
  # calendar_acls), "Delete Failed: Not Found" where they hadn't (Google's wording approximate), and, seen live
  # (2026-10-07, GAM 7.48.14), the leaver's own calendar, whose owner rule GAM can't remove: exit 50, every
  # line one GamGUI's sweep tolerates. A leaver who isn't active isn't visited, and the sweep exits 0.
  scope_key=$(lower "$scope")
  active=$(grep -vF '"suspended": true' "$GAM_MOCK_FIXTURES/print_users.json" | sed -n 's/.*"primaryEmail": "\([^"]*\)".*/\1/p')
  count=$(printf '%s\n' "$active" | grep -c .)
  printf 'Getting all Users, may take some time on a large Google Workspace Account...\nGot %s Users: %s - %s\n' \
    "$count" "$(printf '%s\n' "$active" | head -1)" "$(printf '%s\n' "$active" | tail -1)" 1>&2
  failed=0; n=0
  for user in $active; do
    n=$((n + 1))
    echo "User: $user, Delete Calendar ACLs from 1 Calendar ($n/$count)"
    echo "  Calendar: $user, Delete 1 Calendar ACL"
    if [ "$user" = "$scope_key" ]; then
      printf '    Calendar: %s, Calendar ACL: (Scope: user:%s), Delete Failed: Cannot change your own access level.\n' "$user" "$scope" 1>&2
      failed=1
    elif grep -qF "\"id\": \"user:$scope_key\"" "$(acl_file "$(lower "$user")")" 2>/dev/null; then
      echo "    Calendar: $user, Calendar ACL: (Scope: user:$scope), Deleted"
    else
      printf '    Calendar: %s, Calendar ACL: (Scope: user:%s), Delete Failed: Not Found\n' "$user" "$scope" 1>&2
      failed=1
    fi
  done
  [ "$failed" = 0 ] || exit 50
  exit 0
fi

# `<user> <owner> remove calendars <UserCalendarEntity>` -> PERMANENTLY delete a secondary calendar, acting as the owner
# (removeCalendars, _modifyRemoveCalendars, :55658-55685 at 7.51.00; GAM's footgun: `delete calendars` only unsubscribes).
# _validateUserGetCalendarIds (:55396-55451) acts as the owner: one who isn't a user fails at the token, Calendar off exits
# 73; then "User: <u>, Remove 1 Calendar" (entityPerformActionNumItems), and one level in, "  User: <u>, Calendar: <c>,
# Removed", or "…, Remove Failed: <why>", exit 50: a calendar Google can't find ("Not Found"), one the person isn't the data
# owner of (Google's 403, "Forbidden"; wording approximate), and their own primary ("Cannot delete primary calendar.";
# approximate). Google gives a secondary calendar one data owner (Calendars resource, `dataOwner`), and only they can delete
# it: a co-owner (an `owner` rule) is refused like anyone else. Unproved live: docs/live-verification.md, Calendars.
# With GAM_MOCK_STATE the calendar is then gone: its rules, events and list entries read as an unknown calendar.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "remove" ] && [ "${4:-}" = "calendars" ]; then
  [ -n "${5:-}" ] || missing_arg "UserCalendarEntity"
  [ $# -eq 5 ] || invalid_arg "$6"
  user=$(lower "$2"); cal="$5"; key=$(calendar_key "$5")
  known_user "$user" || not_a_user "$user" Remove
  if calendar_off "$user"; then calendar_service_off "$user"; fi
  echo "User: $user, Remove 1 Calendar"
  file=$(acl_file "$key")
  if [ "$key" = "$user" ]; then
    printf '  User: %s, Calendar: %s, Remove Failed: Cannot delete primary calendar.\n' "$user" "$cal" 1>&2; exit 50
  elif [ -z "$file" ] || calendar_removed "$key"; then
    printf '  User: %s, Calendar: %s, Remove Failed: Not Found\n' "$user" "$cal" 1>&2; exit 50
  elif [ "$(calendar_owner "$key")" != "$user" ]; then
    printf '  User: %s, Calendar: %s, Remove Failed: Forbidden\n' "$user" "$cal" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/calendars_removed"; : > "$GAM_MOCK_STATE/calendars_removed/$key"
  fi
  printf '  User: %s, Calendar: %s, Removed\n' "$user" "$cal"
  exit 0
fi

# Whether <user> is in <group> as Google counts it for access: listed, in a group listed in it (to a bounded depth), or
# a known account where the CUSTOMER row (everyone in the organization) is a member. A subshell: it recurses.
in_group() (  # <group, lowercased> <user, lowercased> [depth]
  [ "${3:-0}" -lt 5 ] || exit 1
  rows=$(members_of "$1")
  printf '%s\n' "$rows" | grep -qF "\"email\": \"$2\", " && exit 0
  printf '%s\n' "$rows" | grep -qF '"type": "CUSTOMER"' && known_user "$2" && exit 0
  for nested in $(printf '%s\n' "$rows" | grep -F '"type": "GROUP"' | sed -n 's/^{"email": "\([^"]*\)", .*/\1/p'); do
    in_group "$(lower "$nested")" "$2" $((${3:-0} + 1)) && exit 0
  done
  exit 1
)
can_see_calendar() {  # <user, lowercased> <rules file>: whether a rule gives them any access (see below)
  granted=$(grep -vF '"role": "none"' "$2" || true)
  printf '%s\n' "$granted" | grep -qF -e '{"id": "default", ' -e "{\"id\": \"user:$1\", " -e "{\"id\": \"domain:${1#*@}\", " && return 0
  for group in $(printf '%s\n' "$granted" | sed -n 's/^{"id": "group:\([^"]*\)", .*/\1/p'); do
    in_group "$(lower "$group")" "$1" && return 0
  done
  return 1
}

# `gam user <email> add calendars <id> [selected <B>] …` (addCalendars, _processCalendarList, :55465-55499): put
# the calendar in the person's list, GAM acting as them. One who isn't a user fails as any per-user call does;
# Calendar off, or an account Google is still setting up, exits 73 from validateCalendar, before GAM steps in
# a level, so unindented. Each calendar's line is printed one level in (Ind.Increment, two spaces per level,
# gamlib/glindent.py): `  User: <u>, Calendar: <c>, Added` on success; a calendar GAM can't get, or one already
# in their list (Google's `duplicate`, plan Q7), `  User: <u>, Calendar: <c>, Add Failed: <why>`, exit 50
# (Google's words approximate). A calendar the person has no access to is one Google can't find for them:
# calendarList.insert answers 404 Not Found (developers.google.com/workspace/calendar/api/v3/reference/calendarList/insert:
# the calendar must be one the user can see), so it fails as a missing one does. Access is a rule naming them (`user:`),
# a group they are in (`group:`, as a write left it; see in_group), their domain (`domain:`), or `default`; a rule whose
# role is `none` gives none. With GAM_MOCK_STATE the calendars added are kept in
# $GAM_MOCK_STATE/subscribed/<user> (`print calendars` doesn't list them yet).
# SUBFAIL: GamGUI's trigger for a subscribe GAM refuses (the partial-share path).
if [ "${1:-}" = "user" ] && [ "${3:-}" = "add" ] && [ "${4:-}" = "calendars" ]; then
  [ -n "${5:-}" ] || missing_arg "UserCalendarAddEntity"
  case "$*" in
    *SUBFAIL*) echo "ERROR: 403: Not authorized to act as user" 1>&2; exit 1 ;;
  esac
  user=$(lower "$2"); cal="$5"; key=$(calendar_key "$5"); shift 5
  while [ $# -gt 0 ]; do
    case "$1" in
      selected|hidden) need_value $# "Boolean"; need_bool "$2"; shift 2 ;;
      color|colorindex|colorid|backgroundcolor|foregroundcolor|summary) need_value $# "String"; shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  known_user "$user" || not_a_user "$user" Add
  if still_provisioning "$user" || calendar_off "$user"; then calendar_service_off "$user"; fi
  rules=$(acl_file "$key")
  if [ -z "$rules" ] || ! can_see_calendar "$user" "$rules"; then
    printf '  User: %s, Calendar: %s, Add Failed: Not Found\n' "$user" "$cal" 1>&2; exit 50
  fi
  listed=""
  if [ -f "$GAM_MOCK_FIXTURES/user_calendars/$user.json" ] && grep -qF "\"id\": \"$key\"" "$GAM_MOCK_FIXTURES/user_calendars/$user.json"; then listed=1; fi
  if [ -n "${GAM_MOCK_STATE:-}" ] && [ -f "$GAM_MOCK_STATE/subscribed/$user" ] && grep -qxF "$key" "$GAM_MOCK_STATE/subscribed/$user"; then listed=1; fi
  if [ -n "$listed" ]; then
    printf '  User: %s, Calendar: %s, Add Failed: Duplicate\n' "$user" "$cal" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/subscribed"
    printf '%s\n' "$key" >> "$GAM_MOCK_STATE/subscribed/$user"
  fi
  printf '  User: %s, Calendar: %s, Added\n' "$user" "$cal"
  exit 0
fi

# `gam user <email> add|create event <UserCalendarEntity> [id <S>] <EventAttribute>+ [<notification>]`
if [ "${1:-}" = "user" ] && { [ "${3:-}" = "add" ] || [ "${3:-}" = "create" ]; } && [ "${4:-}" = "event" ]; then
  [ -n "${5:-}" ] || missing_arg "UserCalendarEntity"
  user="$2"; cal="$5"; shift 5
  attrs=0
  while [ $# -gt 0 ]; do
    case "$1" in
      id) need_value $# "String"; shift 2 ;;
      summary|description|location|attendee|optionalattendee|timezone|color|recurrence|resource)
        need_value $# "String"; shift 2; attrs=$((attrs + 1)) ;;
      start|starttime|end|endtime)
        need_value $# "Time"
        if [ "$2" = "allday" ]; then need_date "${3:-}"; shift 3; else shift 2; fi
        attrs=$((attrs + 1)) ;;
      allday|birthday) need_value $# "Date"; need_date "$2"; shift 2; attrs=$((attrs + 1)) ;;
      available|tentative|googlemeet|hangoutsmeet|noreminders) shift; attrs=$((attrs + 1)) ;;
      notifyattendees) shift ;;
      sendnotifications) need_value $# "Boolean"; need_bool "$2"; shift 2 ;;
      sendupdates)
        case "${2:-}" in all|externalonly|none) ;; *) invalid_choice "${2:-}" "all|externalonly|none" ;; esac
        shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  [ "$attrs" -gt 0 ] || missing_arg "EventAttribute"
  check_exists "User" "$user"
  echo "User: $user, Calendar: $cal, Event: MockEvent_1, Added"
  exit 0
fi

# `<calendars> <id> delete events [<EventEntity>] [doit] [<EventNotificationAttribute>]` (doCalendarsDeleteEvents,
# :43012-43016; getCalendarEventEntity, :42159-42214; _getCalendarDeleteEventOptions, :42936-42950; _deleteCalendarEvents,
# :42952-43010; _validateCalendarGetEventIDs, :42544-42618). Without `doit` GAM only reports what it would delete and does
# NOT delete (ACTION_NOT_PERFORMED_RC, 51; Msg.USE_DOIT_ARGUMENT_TO_PERFORM_ACTION) -- an app that forgot `doit` would show
# "Event deleted." for an event that still exists. With it: a calendar GAM can't get is "Calendar: <c>, Delete Failed: Not
# Found", exit 50 (validateCalendar); then "Calendar: <c>, Delete 1 Event" and, one level in, "  Calendar: <c>, Event: <e>,
# Deleted", or "…, Delete Failed: Not Found" for an event Google doesn't have, "…: Resource has been deleted" for one
# already deleted (Google's 410), exit 50 (wording approximate). Only `eventid <id>`, the form the app sends, is modelled:
# a query would select every matching event. With GAM_MOCK_STATE the event is gone from then on.
if { [ "${1:-}" = "calendars" ] || [ "${1:-}" = "calendar" ]; } && [ "${3:-}" = "delete" ] && [ "${4:-}" = "events" ]; then
  [ -n "${2:-}" ] || missing_arg "CalendarEntity"
  cal="$2"; key=$(calendar_key "$2"); shift 4
  eid=""; doit=""
  while [ $# -gt 0 ]; do
    case "$1" in
      id|eventid) need_value $# "EventID"; [ -z "$eid" ] || not_modelled "delete events with two event ids"; eid="$2"; shift 2 ;;
      doit) doit=1; shift ;;
      notifyattendees) shift ;;
      sendnotifications) need_value $# "Boolean"; need_bool "$2"; shift 2 ;;
      sendupdates)
        case "${2:-}" in all|externalonly|none) ;; *) invalid_choice "${2:-}" "all|externalonly|none" ;; esac
        shift 2 ;;
      batchsize) need_value $# "Integer"; shift 2 ;;
      event|events|q|query|eventquery|matchfield|maxinstances|after|before|starttime|endtime|timemin|timemax|includedeleted|\
      includehidden|singleevents|showdeletedevents|updated|updatedmin|eventtype|eventtypes|privateextendedproperty|\
      sharedextendedproperty|showhiddeninvitations)
        not_modelled "delete events with $1 (it selects events by search; the app names one event)" ;;
      *) invalid_arg "$1" ;;
    esac
  done
  if [ -z "$eid" ]; then
    echo "ERROR: mock: delete events with no event id would select every event - never emitted" 1>&2; exit 2
  fi
  if [ -z "$(acl_file "$key")" ]; then
    printf 'Calendar: %s, Delete Failed: Not Found\n' "$cal" 1>&2; exit 50
  fi
  if [ -z "$doit" ]; then
    printf 'Calendar: %s, Event: 1, Delete not Performed: Use the "doit" argument to perform action\n' "$cal" 1>&2
    exit 51
  fi
  echo "Calendar: $cal, Delete 1 Event"
  if ! event_has "$key" "$eid"; then
    printf '  Calendar: %s, Event: %s, Delete Failed: Not Found\n' "$cal" "$eid" 1>&2; exit 50
  elif event_deleted "$key" "$eid"; then
    printf '  Calendar: %s, Event: %s, Delete Failed: Resource has been deleted\n' "$cal" "$eid" 1>&2; exit 50
  fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/events_deleted"; printf '%s\n' "$eid" >> "$GAM_MOCK_STATE/events_deleted/$key"
  fi
  printf '  Calendar: %s, Event: %s, Deleted\n' "$cal" "$eid"
  exit 0
fi

# `gam user <assignee> create tasklist <TasklistAttribute>* [returnidonly] [formatjson]` -> with
# returnidonly, GAM prints just the new tasklist id. Each list has its own id, and belongs to its user:
# with GAM_MOCK_STATE the mock mints one per call (`tasklists/<id>` holds the user); without it, one per
# user. An address that isn't a user fails on its token, as every per-user call does.
tasklist_owner_id() {  # <user>: the stateless mock's one list id for that user
  printf 'MockTasklist_u%s' "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
}
if [ "${1:-}" = "user" ] && [ "${3:-}" = "create" ] && [ "${4:-}" = "tasklist" ]; then
  user="$2"; shift 4
  idonly=""
  while [ $# -gt 0 ]; do
    case "$1" in
      title) need_value $# "String"; shift 2 ;;
      returnidonly) idonly=1; shift ;;
      formatjson) shift ;;
      *) invalid_arg "$1" ;;
    esac
  done
  known_user "$user" || not_a_user "$user" "Create"
  # The token failure is per account, not per API, so the signature's live wording is ASSUMED here until a
  # live run (onboarding runbook, stage C) shows the task list's.
  if still_provisioning "$user"; then not_ready_token "$user" "Tasklist Create"; fi
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    mkdir -p "$GAM_MOCK_STATE/tasklists"
    id="MockTasklist_$(( $(ls "$GAM_MOCK_STATE/tasklists" | wc -l) + 1 ))"
    printf '%s' "$user" > "$GAM_MOCK_STATE/tasklists/$id"
  else
    id=$(tasklist_owner_id "$user")
  fi
  if [ -n "$idonly" ]; then echo "$id"; else echo "User: $user, Tasklist: $id, Added"; fi
  exit 0
fi

# `gam user <a> create task <TasklistEntity> <TaskAttribute>* [parent <id>] [previous <id>]` -> a task on
# the list. Only a list `create tasklist` made for this same user takes it: GAM reports any other as the
# insert's failure against the user, list and task (processTasks, gam/__init__.py:80637-80638, exit 50;
# Google's "Not Found" assumed, not captured). Before, ANY id passed, and then one fixed id passed for
# everyone, so "Created N of N" proved nothing (the mock lied). The token and the new-account lag are per
# account, as for every per-user call.
if [ "${1:-}" = "user" ] && [ "${3:-}" = "create" ] && [ "${4:-}" = "task" ]; then
  [ -n "${5:-}" ] || missing_arg "TasklistEntity"
  user="$2"; list="$5"; shift 5
  title=""
  while [ $# -gt 0 ]; do
    case "$1" in
      title) need_value $# "String"; title="$2"; shift 2 ;;
      notes|due|parent|previous) need_value $# "String"; shift 2 ;;
      status)
        case "${2:-}" in needsaction|completed) ;; *) invalid_choice "${2:-}" "needsaction|completed" ;; esac
        shift 2 ;;
      *) invalid_arg "$1" ;;
    esac
  done
  known_user "$user" || not_a_user "$user" "Create"
  if still_provisioning "$user"; then not_ready_token "$user" "Task Create"; fi
  owner=""
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    case "$list" in */*|.*) ;; *) [ -f "$GAM_MOCK_STATE/tasklists/$list" ] && owner=$(cat "$GAM_MOCK_STATE/tasklists/$list") ;; esac
  elif [ "$list" = "$(tasklist_owner_id "$user")" ]; then
    owner="$user"
  fi
  if [ "$owner" != "$user" ]; then
    printf '  User: %s, Tasklist: %s, Task: %s, Create Failed: Not Found\n' "$user" "$list" "$title" 1>&2
    exit 50
  fi
  echo "User: $user, Tasklist: $list, Task: MockTask_1, Created"
  exit 0
fi

# `gam sendemail [recipient|to] <RecipientEntity> [subject <S>] [message <S>] [html [<B>]] ...` -> send.
# Real GAM 400s on a bad recipient, so a *SENDFAIL* address fails like an invalid `to` header.
if [ "${1:-}" = "sendemail" ]; then
  shift
  case "${1:-}" in recipient|to) shift ;; esac
  [ -n "${1:-}" ] || missing_arg "RecipientEntity"
  to="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      # GAM's subject is getString (minLen 1): an empty one is a usage error before anything is sent.
      subject) need_value $# "String"; [ -n "$2" ] || empty_arg "String"; shift 2 ;;
      from|mailbox|replyto|cc|bcc|message|textmessage|htmlmessage) need_value $# "String"; shift 2 ;;
      html) shift; if is_bool "${1:-}"; then shift; fi ;;
      singlemessage) shift ;;
      *) invalid_arg "$1" ;;
    esac
  done
  case "$to" in
    *SENDFAIL*) echo "ERROR: 400: Bad Request - invalidArgument: Invalid to header" 1>&2; exit 1 ;;
  esac
  echo "Email sent to $to"
  exit 0
fi

# `gam create|add datatransfer|transfer <old> <DataTransferServiceList> <new> [private|shared|all]
#  [releaseresources <Boolean>]` (doCreateDataTransfer, gam/__init__.py:17866-17912 at 7.48.22). GAM resolves
# each owner to a user ID as it reads it (convertEmailAddressToUID, :5997-6013): an address that isn't a user
# ends the command there, before any transfer (entityDoesNotExistExit: the command line, then "User: x, Does
# not exist", ENTITY_DOES_NOT_EXIST_RC; the marking of the bad argument is approximate). The same account
# twice, an alias of the old owner included, is a usage error (:17886-17888). On success GAM prints
# "Transfer Request Performed", then the transfer's ID, services, From and To (:17907-17912; the services are
# the Data Transfer API's app names). With GAM_MOCK_STATE a transfer stays in progress for the old owner
# ($GAM_MOCK_STATE/transfers/<old>), and a second one for them is Google's 409, which GAM's callGAPI doesn't
# expect: systemErrorExit(HTTP_ERROR_RC, 9). An <old> containing CONFLICT409 does the same without state.
transfer_owner() {  # <address>: the primary it resolves to, or the command ends as GAM's lookup does
  owner=$(lower "$1")
  # CONFLICT409 is a trigger, not an account: a pseudo-user, as *pending* is for print datatransfers.
  case "$owner" in *conflict409*) printf '%s' "$owner"; return ;; esac
  if known_user "$owner"; then printf '%s' "$owner"; return; fi
  held=$(duplicate_of "$owner")
  case "$held" in
    "User Alias: "*) printf '%s' "${held##*, User: }"; return ;;
  esac
  printf 'Command: gam %s\n\nERROR: User: %s, Does not exist\n' "$ARGS" "$owner" 1>&2
  exit 56
}
if { [ "${1:-}" = "create" ] || [ "${1:-}" = "add" ]; } && { [ "${2:-}" = "datatransfer" ] || [ "${2:-}" = "transfer" ]; }; then
  [ -n "${3:-}" ] || missing_arg "OldOwnerID"
  old_owner=$(transfer_owner "$3")
  [ -n "${4:-}" ] || missing_arg "DataTransferServiceList"
  services="calendar|datastudio|lookerstudio|data studio|googledrive|gdrive|drive|drive and docs"
  apps=""
  old_ifs=$IFS; IFS=,
  for svc in $4; do
    case "$svc" in
      calendar) app="Calendar" ;;
      datastudio|lookerstudio|"data studio") app="Looker Studio" ;;
      googledrive|gdrive|drive|"drive and docs") app="Drive and Docs" ;;
      *) IFS=$old_ifs; invalid_choice "$svc" "$services" ;;
    esac
    apps="${apps:+$apps,}$app"
  done
  IFS=$old_ifs
  [ -n "${5:-}" ] || missing_arg "NewOwnerID"
  new_owner=$(transfer_owner "$5")
  [ "$old_owner" != "$new_owner" ] || usage_error "New owner must differ from old owner"
  old="$3"; svcs="$4"; new="$5"; shift 5
  while [ $# -gt 0 ]; do
    case "$1" in
      # PRIVACY_LEVEL is a Drive parameter: GAM's _assignAppParameter refuses it (usage error) when no
      # listed app takes it.
      private|shared|all)
        case ",$svcs," in
          *,drive,*|*,googledrive,*|*,gdrive,*|*",drive and docs,"*) ;;
          *) usage_error "No data transfer application for key PRIVACY_LEVEL" ;;
        esac
        shift ;;
      # RELEASE_RESOURCES is a Calendar parameter, a bare word in the grammar (`[release_resources]`): refused the same way
      # when Calendar isn't listed (GamGUI #160). This mock once read it as taking a Boolean, which would refuse the bare
      # word both apps send.
      release_resources)
        case ",$svcs," in
          *,calendar,*) ;;
          *) usage_error "No data transfer application for key RELEASE_RESOURCES" ;;
        esac
        shift ;;
      *) invalid_arg "$1" ;;
    esac
  done
  conflict() { echo "ERROR: 409: conflict - Data transfer already in progress for the user." 1>&2; exit 9; }
  case "$old" in *CONFLICT409*) conflict ;; esac
  if [ -n "${GAM_MOCK_STATE:-}" ]; then
    [ ! -e "$GAM_MOCK_STATE/transfers/$old_owner" ] || conflict
    mkdir -p "$GAM_MOCK_STATE/transfers"
    printf '%s\n' "$new_owner" > "$GAM_MOCK_STATE/transfers/$old_owner"
  fi
  echo "Transfer Request Performed"
  echo "  Transfer ID: MockTransfer_$(printf '%s' "$old_owner" | cksum | cut -d' ' -f1)"
  echo "  Service: $apps"
  echo "  From: $old"
  echo "  To: $new"
  exit 0
fi

# Anything else is unhandled. Fail loudly: a catch-all that succeeded is how the mock used to lie — a
# `delete events` without doit, an invalid calendar role and 23 writes with no handler all "passed".
echo "ERROR: mock: unhandled argv: $*" 1>&2
exit 2
