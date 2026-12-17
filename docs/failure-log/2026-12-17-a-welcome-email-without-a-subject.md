# 2026-12-17 — A welcome email without a subject failed at the end of an onboarding

- **Symptom:** live, a hire's onboarding (account, signature after the wait, two groups, the checklist) ended on the
  welcome email: `GAM failed (unknown, exit=2): ERROR: Empty argument: Expected <Non-empty String>`. Retry held the
  same email and failed the same way: a retry runs what the preview held.
- **Cause:** the welcome email the role sends was saved with a blank subject, its greeting typed into the body. The
  editor's Subject field showed `Welcome to the team, {name}!` as its grey prompt, which reads as a saved subject.
  `RoleStore.saveWelcome` (GamGUI's `set_welcome`) saved it, the preview held `sendemail … subject ""`, and GAM's
  `doSendEmail` reads `subject` with `getString` (minLen 1): a usage error, exit 2, before anything is sent. An empty
  `message` is allowed (`getStringOrFile`, minLen 0).
- **Why not caught:** the mock lied. Its `sendemail` took any value after `subject`, empty included, so
  `theWelcomeIsSentLastAndItsResultSaid` and the plan tests passed. GamGUI has the same gap (its `set_welcome` and its
  mock), and its argv fixture records `subject ""` as a valid build.
- **Fix:** the mock refuses an empty subject in GAM's words. A welcome email can't be saved without a subject
  (`RoleProblem.welcomeSubjectRequired`). `OnboardChanges.refusal`, which Onboard, its Preview button and the CSV of
  hires all call, refuses a welcome email whose subject renders blank for that hire (`{manager}` with no manager is
  blank too), before anything is held. The editor's prompt says Required, and the list marks a welcome email with no
  subject. The builder is unchanged, so GamGUI's argv parity holds; the refusals are listed departures in the runbook.
- **Prevention:** `MockOnboardingTests.anEmptySubjectIsRefusedAsGamDoes`, `RoleStoreTests.aWelcomeEmailNeedsASubject`,
  `OnboardChangesTests.aWelcomeWithoutASubjectRefusesTheSendNotTheHire` and
  `HiresFromCSVTests.aWelcomeWithoutASubjectRefusesItsRow`; the store and mock tests fail on the old code. GamGUI
  back-port: the same three checks, from a GamGUI session.
