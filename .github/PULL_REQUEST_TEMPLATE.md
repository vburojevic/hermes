<!--
Thanks for the pull request. Fill in each section, then delete these hints and every row or line
that doesn't apply. The PR Screenshots check fails while a hint is left in Summary or Screenshots.
How to capture screenshots: CONTRIBUTING.md, "Capturing before and after screenshots".
-->

## Summary

<!-- One to three bullets: what changes for the person using the app. Then the issue and the areas
(the docs/<area>.md each one touches). -->

-

Closes #
Areas:

## Screenshots: before and after

<!-- Required when anything visible changes. Capture both sides against Tools/mock-hermes with the
same launch flags: Before on main, After on this branch. Drag each image into its cell so GitHub
hosts it; a short .mp4 or .mov goes on its own line under the table, so it plays. Never commit
screenshots, and leave keys, addresses, names and local paths out. Delete the rows that don't apply.
If nothing visible changed, delete the table and tick the box. -->

| Surface | Before | After |
|---|---|---|
| iPhone, light | | |
| iPhone, dark | | |
| iPad, light | | |
| iPad, dark | | |
| Mac, light | | |
| Mac, dark | | |

- [ ] Non-visual change (no UI or layout changes)

## Checked

<!-- Tick what you ran and delete the lines that don't apply. No Mac? Tick the CI line instead of
the builds: CI runs them on every pull request, forks included. -->

- [ ] `swift test` in `Packages/HermesKit` passes
- [ ] iPhone and Mac Debug builds succeed with no warnings in our code
- [ ] No Mac here: the Swift tests and both builds were left to CI
- [ ] Relay: `npm run typecheck` and `npm test` pass
- [ ] Mock: `python3 -I -m unittest discover -s Tools/mock-hermes/tests` passes
- [ ] Plugins: their tests pass against a Hermes Agent checkout
- [ ] Seen working against the mocks. Scenarios and launch flags used:
- [ ] Checked on iPhone, iPad (portrait and landscape) and Mac, in light and dark
- [ ] Dynamic Type, VoiceOver and Reduce Motion checked where the change touches them
- [ ] New or changed gateway calls have a mock shaped like the real one, refusals included
- [ ] The `docs/<area>.md` it changes is updated

## Review notes

<!-- Optional: design decisions, edge cases, protocol changes, risks and follow-ups. Delete the
section when there's nothing to add. -->
