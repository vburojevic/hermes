# Contributing to Hermes

Thanks for wanting to make Hermes better. Bug reports, ideas and pull requests are all welcome.
Hermes is in public beta, so reports from real use are worth a lot. Everyone taking part follows the
[Code of Conduct](CODE_OF_CONDUCT.md).

**Contents:** [Good first issues](#good-first-issues) · [Reporting a bug](#reporting-a-bug) ·
[Ideas and questions](#ideas-and-questions) · [Where to start](#where-to-start) ·
[No Mac or Xcode?](#no-mac-or-xcode) · [Making a change](#making-a-change) ·
[Running the tests](#running-the-tests) ·
[Capturing before and after screenshots](#capturing-before-and-after-screenshots) ·
[Pull requests](#pull-requests) · [Style](#style)

## Good first issues

New here? Issues labelled
[`good first issue`](https://github.com/vburojevic/hermes/issues?q=is%3Aissue%20state%3Aopen%20label%3A%22good%20first%20issue%22)
are small and well described, and
[`help wanted`](https://github.com/vburojevic/hermes/issues?q=is%3Aissue%20state%3Aopen%20label%3A%22help%20wanted%22)
ones are where a hand is most welcome. Say in the issue that you're taking it, so two people don't
do the same work.

## Reporting a bug

Open an issue with what you did, what you expected and what happened instead. Say which device and
OS version you're on, which Hermes Agent version your gateway runs (Settings shows it), and whether
Bot Mode is on. Screenshots or a screen recording help a lot. Please leave keys, addresses and
anything private out of them.

Security problems are different: report them privately, as [SECURITY.md](SECURITY.md) describes.
Problems with Hermes Agent itself (the agent, the gateway or its tools) belong with
[Nous Research](https://github.com/NousResearch/hermes-agent/issues).

## Ideas and questions

Start a discussion: [Ideas](https://github.com/vburojevic/hermes/discussions/categories/ideas) for
something you'd like Hermes to do, [Q&A](https://github.com/vburojevic/hermes/discussions/categories/q-a)
for help. When an idea is accepted it becomes an issue, and the
[roadmap](https://github.com/users/vburojevic/projects/1) shows what's being worked on now and next.

## Where to start

You don't need a real Hermes Agent or a paid model for any of it: the mocks in `Tools/mock-hermes`
play the gateway and the backend, with scenarios for approvals, Bots, the Board, the Inspector and
more.

| You want to work on | Where it lives | What you need |
|---|---|---|
| The app on iPhone, iPad and Mac | [`App/`](App/), [`Push/`](Push/), [`Packages/HermesKit/`](Packages/HermesKit/) | A Mac with Xcode 27 and XcodeGen; or no Mac at all, and CI builds it for you |
| The mocks | [`Tools/mock-hermes/`](Tools/mock-hermes/) | Python 3.10 or later, nothing to install |
| The app's Hermes plugins | [`Tools/hermes-app-push/`](Tools/hermes-app-push/), [`Tools/hermes-app-widgets/`](Tools/hermes-app-widgets/) | Python and a Hermes Agent checkout to test against |
| The push relay | [`Relay/`](Relay/) | Node 20 or later (CI uses 24) |
| Docs | [`docs/`](docs/README.md), one document per area of the app | A text editor |

[docs/development.md](docs/development.md) has the setup for each, and [AGENTS.md](AGENTS.md) is
the shortest list of the rules the code keeps: concurrency, security, copy and accessibility. It's
written for coding agents, but it's worth reading either way. Before changing an area, read its
document in [docs/](docs/README.md): it says what the area does, which Hermes calls sit behind it
and how to check it.

## No Mac or Xcode?

You can still contribute to the app. Every pull request, a fork's included, runs CI on GitHub
Actions at no cost to you: the Swift tests, the iPhone and Mac builds with the no-warnings check,
and the relay, mock and plugin tests, each job when your change touches its files. The workflows
run with read-only access and no secrets, so a fork's pull request runs exactly what one from this
repository does. Push your branch, open the pull request, and the **CI** check tells you what
passed and what to fix.

The mocks, the plugins, the relay and the docs need no Mac at all.

## Making a change

1. For anything bigger than a small fix, agree on the shape of it first, in the issue or the idea's
   discussion.
2. Set up the project ([docs/development.md](docs/development.md)) and run it against the mocks.
   In two minutes, on a Mac:

   ```sh
   brew install xcodegen && xcodegen generate
   python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642
   ```

   Open `Hermes.xcodeproj`, pick the **Hermes** scheme, and run Hermes Dev with these arguments
   (Product → Scheme → Edit Scheme → Arguments):

   ```
   -HERMES_BOOTSTRAP_URL http://127.0.0.1:18642 -HERMES_BOOTSTRAP_KEY dev-key-0123456789abcdef
   -HERMES_BOOTSTRAP_BACKEND http://127.0.0.1:19119
   ```

   On the Mac, start it from Terminal with `Scripts/run-mac-dev.sh` and the same arguments: it
   runs the build in `build/DerivedData-mac`, or the one `--app` names, and keeps the run's data
   and settings apart from the Hermes Dev you already use
   ([how](docs/development.md#before-and-after-screenshots)).
3. Make the change, with tests in `Packages/HermesKit/Tests` for any logic it adds, and a mock for
   any new gateway call, shaped like the real one in the Hermes Agent source, refusals included.
4. Run the tests for what you touched ([below](#running-the-tests)), and see it working against
   the mocks on iPhone, iPad and Mac, in light and dark.
5. Update the area's document in `docs/` when what it describes changes.
6. Open a pull request ([below](#pull-requests)).

## Running the tests

Run the ones for what you changed; CI runs them all again on your pull request.

```sh
# The app's logic: HermesKit, no simulator needed
(cd Packages/HermesKit && swift test)

# The iPhone and Mac builds, then the no-warnings check on each log; a failed build prints the
# end of its log and stops there
mkdir -p build
xcodebuild -project Hermes.xcodeproj -scheme Hermes -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData -jobs 5 build \
  > build/build-ios.log 2>&1 || { tail -n 40 build/build-ios.log; false; } &&
  Scripts/check-build-warnings.sh build/build-ios.log
xcodebuild -project Hermes.xcodeproj -scheme Hermes -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData-mac -jobs 5 build \
  > build/build-mac.log 2>&1 || { tail -n 40 build/build-mac.log; false; } &&
  Scripts/check-build-warnings.sh build/build-mac.log

# The UI tests, with the mock running
xcodebuild -project Hermes.xcodeproj -scheme HermesUITests -jobs 5 -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# The mocks
python3 -I -m unittest discover -s Tools/mock-hermes/tests

# The push relay
(cd Relay && npm ci && npm run typecheck && npm test)

# The plugins, against the Hermes Agent version CI pins (needs uv), with a throwaway home
git clone --depth 1 --branch v0.23.1 https://github.com/NousResearch/hermes-agent.git \
  build/hermes-agent
(cd build/hermes-agent && uv sync --locked --python 3.14 --extra all --group dev)
home="$(mktemp -d)"
HOME="$home" HERMES_HOME="$home/.hermes" HERMES_SOURCE="$PWD/build/hermes-agent" \
  build/hermes-agent/.venv/bin/python -m pytest Tools/hermes-app-push/tests --import-mode=importlib
```

Run the widgets plugin's tests the same way, with `Tools/hermes-app-widgets/tests`. Never point a
test at your own `~/.hermes` or a real gateway.

## Capturing before and after screenshots

A pull request that changes anything visible shows it: **Before** from `main`, **After** from your
branch, both against the mocks with the same launch flags. Reviewers read the screenshots first,
so they decide how fast a change gets reviewed. The full recipe is in
[docs/development.md](docs/development.md#before-and-after-screenshots); in short:

- **iPhone and iPad.** Fix the status bar, pick the look, launch, capture:

  ```sh
  xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100
  xcrun simctl ui booted appearance dark
  xcrun simctl io booted screenshot after-iphone-dark.png
  ```

- **Mac.** Run Hermes Dev from Terminal with `Scripts/run-mac-dev.sh`, so your own Hermes Dev
  keeps its data and settings, and `-HERMES_MAC_DRIVE "look dark"` for the look. Capture the
  window with ⇧⌘4, then Space.
- **Light and dark**, on each platform the change touches, iPad in both orientations when its
  layout changed. A short `.mp4` or `.mov` shows motion better than stills.
- **Drag them into the pull request's table**, so GitHub hosts them. Never commit screenshots,
  and leave keys, addresses, names and local paths out of them and of the description.

## Pull requests

The [pull request template](.github/PULL_REQUEST_TEMPLATE.md) fills in when you open one. Fill in
every section and delete the hints and the rows that don't apply.

- **Small and focused.** One change per pull request; a refactor or a fix found on the way gets
  its own.
- **Summary first.** One to three bullets on what changes for the person using the app, the issue
  it closes (`Closes #123`) and the areas it touches.
- **Before and after.** Screenshots for anything visible. If you changed UI files but nothing
  visible, tick `Non-visual change (no UI or layout changes)` instead.
- **The checks you ran**, and the mock scenarios and launch flags you used to see it work.
- **Mock parity.** A new or changed gateway call has its mock in `Tools/mock-hermes`, in the same
  pull request.
- **Nothing private.** No keys, gateway addresses, real names, home folder paths or anything from
  a real gateway, in code, screenshots, commits or the description.

Then wait for the checks. **CI** runs the tests and the builds, and **PR Screenshots** checks the
description; each says what to fix when it fails
([docs/development.md](docs/development.md#checks-continuous-integration)).

## Style

Match the code around you. The app is Swift 6 with strict concurrency and SwiftUI throughout; logic
lives in models and HermesKit, not in views. Copy in the app is plain, short and specific: say what
happens, not how it's built. Commit subjects describe the change for the person using the app, area
first, for example `Board: a card that needs you opens where you can answer it`
([AGENTS.md](AGENTS.md#commits) has the rest).

## License of contributions

By contributing, you agree that your contributions are licensed under the same license as the
project (see [LICENSE](LICENSE)).
