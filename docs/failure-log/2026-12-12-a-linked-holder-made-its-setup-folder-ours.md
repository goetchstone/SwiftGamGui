# 2026-12-12 — A linked Application Support folder made a setup folder there ours

- **Symptom:** found in GamGUI's review (its failure-log 2026-12-12), proved there by running it, not live. With the
  app's own Application Support folder (`SwiftGamGui`) a link to another folder, a `setup` folder inside that one
  counted as the setup folder: `prepare` accepted it, and a Choose Folder… import of credentials the operator keeps
  there would wipe them.
- **Cause:** `SetupFolder.prepare` and `isSetupFolder` open the folder with `O_NOFOLLOW`, which checks only the last
  name in the path; the folder holding it was followed.
- **Why not caught:** `aLinkInItsPlaceIsRefused` put the link at the setup folder itself, never one level up.
- **Fix:** `holderIsAFolder` checks the holding folder with `lstat`; `prepare` refuses (`unsafe`) and `isSetupFolder`
  answers false when it is a link or not a folder. The signature, role and other stores already saved atomically
  (`SignatureStore.writeFile`), so GamGUI's other finding doesn't apply here.
- **Prevention:** `aLinkedHolderIsRefusedAndNothingInItIsOurs` in `SetupFolderTests`; it fails on the old code.
