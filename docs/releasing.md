# Releasing (maintainers)

Official builds are released by Caffeinated Code with `Scripts/release.sh`. It needs the studio's
signing identities and keys, which live in its secret stores and never in this repository, so it
only works where those are: the Release workflow on GitHub Actions, through its `release`
environment, and the studio's trusted MacBook (§Where releases run). Forks build and sign with their own team (see [development.md](development.md)).

```sh
Scripts/release.sh --dry-run        # sign, validate, notarize and package; publish nothing
Scripts/release.sh                  # ship iOS to TestFlight and the Mac DMG
```

**Every release ships iOS and macOS together** (the maintainers' standing rule since 2026-10-28). There
is no one-platform release: `release.sh` refuses `--ios-only` and `--mac-only`, and the workflow has
no platform choice. If one leg fails (an upload, notarization, the appcast), the release reports it.
Fix the cause and release both again under a new build number, never one platform alone.

- **iPhone and iPad → TestFlight.** The app and its four extensions (notifications, requests,
  widgets and share) are signed with the studio's Apple Distribution identity and App Store
  profiles, validated and uploaded. The app's profile is "Hermes App Store iCloud": it carries the
  iCloud key-value entitlement that keeps plugins hidden from Suggested in sync (docs/plugins.md
  §9.3). The share extension's is "Hermes Share App Store". Internal testers get every build
  automatically, and every build goes to the public beta too (§Public TestFlight below).
- **Mac → a notarized DMG with Sparkle.** Developer ID signed (Sparkle's nested code and the Share
  extension re-signed inside-out with the Hardened Runtime) with the "Hermes Developer ID" profile,
  which allows the same iCloud key-value entitlement and is embedded in the app. The Share extension
  embeds its own "Hermes Share Developer ID" profile; both allow the team-prefixed App Group the
  app and the extension share (docs/composer.md §8.6). The release checks both profiles and the
  group's entitlements, then the app is notarized and stapled, then
  published with its `appcast.xml` as a release on
  [vburojevic/hermes-releases](https://github.com/vburojevic/hermes-releases). The app reads
  `…/releases/latest/download/appcast.xml`. That repository stays where it is: every Mac build has
  the feed's URL built in.
- **Source → a tag, a release and the changelog** (§Public release below).
- **The changelog in the app.** Both builds carry [CHANGELOG.md](../CHANGELOG.md), with this
  build's section in it (§Changelog in the app below).

Signing identities are loaded into a temporary keychain that is deleted when the script exits;
nothing is minted, and the login keychain is left as it was. Sparkle's EdDSA public key is built into
every Mac release, so its private half must never change. Build numbers are UTC `yyMMddHHmm`, and
the script refuses to ship a Release build that still contains the Debug demo code.

## Where releases run

Releases run in the **Release** workflow (`.github/workflows/release.yml`) on a GitHub-hosted Mac
(the `xcode-27` runner, Xcode 27.2), a fresh one each run. The trusted MacBook can still run the same
script (§On the MacBook).

### Through GitHub Actions

1. **A dry run first**, whenever the workflow, the script or a secret has changed. Start it by hand:
   Actions → Release → Run workflow, with **dry-run** chosen, or

   ```sh
   gh workflow run release.yml --repo vburojevic/hermes --ref main -f mode=dry-run
   ```

   It signs, validates, notarizes and packages, and publishes nothing. Check its log for
   `push entitlements ok`, `iCloud key-value entitlement ok` (once for iOS, once for macOS), two
   `Accepted` notarizations and `macOS: dry run`, and its artifacts for the DMG and the appcast.
   A dry run can build any branch.
2. **Then the release**: the same with **release** chosen (`-f mode=release`). It builds only
   `main`, and only a commit that is on `origin/main`, and always ships both platforms.

The workflow only starts by hand: a tag can't start it, because the release makes its own tag at
the end. One release runs at a time, with a five-hour limit. The build number comes from the run's
creation time, which a re-run keeps, so a re-run ships under the same number and can't publish
twice; the `build_number` input reuses one on purpose (finishing the Mac after a failed appcast,
say).

Before the script runs, the job selects Xcode 27.2, frees disk by deleting the runner's older
Xcodes when less than 30 GB is free, installs a pinned, checksum-checked XcodeGen and `asc`, and
checks the other tools (OpenSSL 3 among them). The job's token can only read the repository.

The secrets live in the repository's `release` environment, which only the maintainers can change.
One step writes each into its own owner-only file in an owner-only folder under the runner's
temporary directory; only that folder's path (`HERMES_CI_SECRETS_DIR`) reaches
`Scripts/release.sh`, so no secret is in the environment that xcodebuild and the other tools see.
The script sees `GITHUB_ACTIONS=true` and then reads its secrets from those files instead of
Infisical: each one where it's used, masked in the log (`::add-mask::`) before anything prints, and
never put in the job's environment or argv. It shreds the folder when it exits, and the job shreds
it again whatever happened. Its keychain is the run's own, alone in the search list and the default,
and deleted on exit, a cancel or a failure. The secrets mirror Infisical, which stays the source of
truth; rotate a value in both:

| Environment secret | What it is | Source |
|---|---|---|
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_B64` | the studio's App Store Connect key 8BNZ87QD3D | `/shared/apple` |
| `APPLE_DISTRIBUTION_CERT_BASE64`, `_PASSWORD` | the Apple Distribution identity | the signing escrow |
| `DEVELOPER_ID_APPLICATION_CERT_BASE64`, `_PASSWORD` | the Developer ID Application (G2) identity | the signing escrow |
| `HERMES_SPARKLE_ED_PRIVATE_KEY` | Sparkle's EdDSA key | `/hermes/ci` `SPARKLE_ED_PRIVATE_KEY` |
| `HERMES_GITHUB_TOKEN` | releases on both repositories, the tag and the CHANGELOG push (not read by a dry run) | `/hermes/ci` |

#### Setting up the `release` environment

A maintainer with admin rights on the repository does this once, and again for each rotation:

1. **Settings → Environments → New environment**, named `release` (the workflow's
   `environment: release`).
2. **Required reviewers:** add the maintainers, so every run waits for one of them to approve it
   before any secret is read. Tick **Prevent self-review** when there is more than one maintainer.
3. **Deployment branches and tags:** leave it open if dry runs of other branches should keep
   working, or choose **Selected branches** with `main` only, which also limits dry runs to `main`.
   A release builds only `main` either way.
4. **Environment secrets:** the nine in the table above. Set them with `gh`, which reads each value
   from a hidden prompt or from standard input, so no value lands in the shell's history or argv:

   ```sh
   repo=vburojevic/hermes
   for name in ASC_KEY_ID ASC_ISSUER_ID APPLE_DISTRIBUTION_CERT_PASSWORD \
     DEVELOPER_ID_APPLICATION_CERT_PASSWORD HERMES_GITHUB_TOKEN; do
     gh secret set "$name" --env release --repo "$repo"    # paste the value at the prompt
   done
   base64 -i <the .p8 key> | gh secret set ASC_PRIVATE_KEY_B64 --env release --repo "$repo"
   base64 -i <the Apple Distribution .p12> \
     | gh secret set APPLE_DISTRIBUTION_CERT_BASE64 --env release --repo "$repo"
   base64 -i <the Developer ID Application .p12> \
     | gh secret set DEVELOPER_ID_APPLICATION_CERT_BASE64 --env release --repo "$repo"
   gh secret set HERMES_SPARKLE_ED_PRIVATE_KEY --env release --repo "$repo"
   gh secret list --env release --repo "$repo"    # names and dates only, never values
   ```

   Take each value from the source the table names. Delete any decoded key or `.p12` copy you made
   once it's set, and run a dry run to check the new values.

The run uploads one artifact, `hermes-release-<build number>`, kept for 30 days, even when the run
fails: the step logs (`*.log`), App Store Connect's validation answer (`validate-iOS.json`), the
notarization answers (`notary-*.json`), `appcast.xml`, What to Test (`whats-new.txt`), the release
notes (`release-notes.md`), the public beta's answer (`public-testflight.json`) and the DMG
(`Hermes-*.dmg`). Never the work folder, the export options or the archives. The archives build in
`build/DerivedData-release`, so the Sparkle tools are the ones this release resolved.

The secrets block of `Scripts/release.sh` (between `# >>> secrets` and `# <<< secrets`) can be
checked without real secrets: source it in a shell with `GITHUB_ACTIONS=true` and
`HERMES_CI_SECRETS_DIR` set to a 0700 folder of 0600 dummy files, and call `secrets_json`,
`secret_file`, `ci_asc_key` and `ci_shred_secrets`.

### On the MacBook

The MacBook runs the same script from a clean detached checkout of `origin/main`, as before:
`nohup nice -n 15 Scripts/release.sh`. Without `GITHUB_ACTIONS` set it reads the identities and the
Sparkle key from its Infisical login, the App Store Connect key from its file, and publishes with
its own `gh` and git sign-in. Its keychain joins the search list for the run and locks after two
idle hours.

## Public TestFlight

Every release puts its iOS build in the public beta, the "Public Beta" group
([testflight.apple.com/join/CVhbq8Ur](https://testflight.apple.com/join/CVhbq8Ur)), and submits it for
beta review. The step runs after the Mac, so the build has finished processing by then:

1. `asc publish testflight` finds the build by number, waits until it's VALID (up to an hour), sets
   its What to Test, adds it to the group and submits it for review.
2. What to Test comes from the commit subjects since the previous release
   (`Scripts/release_notes.py testflight`): plain text, under TestFlight's 4,000 characters, saying
   it's a beta and where to report bugs.
3. The script then prints the build's external state, such as `WAITING_FOR_BETA_REVIEW` or
   `BETA_APPROVED`.

App Store Connect can refuse the submission, for example when another build is still waiting for
review. The script then prints what it said, and the release still succeeds. Add the build later
with the same command, or in App Store Connect.

## Changelog in the app

What's New and Settings → Version History read the CHANGELOG.md the app ships with
(docs/onboarding.md §5, docs/settings.md §8). `project.yml` copies it into both apps as a
resource, so before archiving, the script writes this build's section into it, the same section
§Public release commits later (`release_notes.py changelog`, the notes since the previous tag).
The file stays uncommitted until then; a release that stops before the commit, a dry run
included, restores it. The script refuses a checkout whose CHANGELOG.md already has uncommitted
changes, and checks that each archived app's copy has the build's section.

A Debug build carries the CHANGELOG.md of its checkout, without a section for its own build:
What's New and Version History treat the newest build there as the running one.

## Public release

Every release (not a dry run) records what it shipped on this repository, after the builds are out:

1. It tags the commit it was built from `v<version>-<build>` (`v1.0-2610211200`) and publishes a
   GitHub release for it on [vburojevic/hermes](https://github.com/vburojevic/hermes/releases),
   titled "Hermes 1.0 beta (2610211200)". While `BETA=1` in `release.sh` it is marked pre-release.
   The release on hermes-releases never is: Sparkle and the website read that repository's
   *latest* release, which skips pre-releases.
2. The notes come from the commit subjects since the previous tag (`Scripts/release_notes.py`),
   grouped by area, with links to TestFlight, the Mac DMG and hermesapp.dev. Subjects are written
   as release notes (AGENTS.md, Commits); docs, tests, mocks and release tooling are left out, and
   so is a commit that changes no files or only the repository's agent setup (its agent skills and
   instructions), whatever its subject. A line that lands twice is listed once. A subject that
   reached `main` in the wrong words is corrected in `Scripts/release-note-corrections.txt`, which
   can also leave a commit out.
3. It adds the same list to [CHANGELOG.md](../CHANGELOG.md) as the newest "Build" section under the
   version's heading (already there from §Changelog in the app) and commits it as
   `Changelog: Hermes 1.0 beta (2610211200)` with the repository's identity. `main` usually moves
   during a release, so the commit is replayed onto the newest `origin/main` in a clean temporary
   worktree and pushed, and fetched and replayed once more if `main` moves again. If both fail (a
   conflict in CHANGELOG.md, say), the release still succeeds and says which commit to cherry-pick.

A rerun that finds the release already made skips this step,
and so does any release while the repository is still private.
When Hermes leaves the beta, set `BETA=0` and rename the CHANGELOG's next heading.
