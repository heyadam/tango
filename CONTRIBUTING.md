# Contributing to tango

Thanks for helping. This file covers how to propose a change, set up a build, and open a pull request that is easy to review. [`AGENTS.md`](AGENTS.md) is the technical guide: the layout, the conventions and the rules every change follows. Read it before you write code.

## What helps most

- **Bug reports** with a way to reproduce them.
- **Bug fixes**, each with a test that fails without the fix.
- **Features from the spec.** [`tango-product-spec.md`](tango-product-spec.md) says what the product is for, and [`docs/spec-status.md`](docs/spec-status.md) lists what is built and what is not. "Not built" is a good place to look.
- **Docs** that are wrong or out of date. Each file in [`docs/`](docs) should stay true to the code.
- **Extensions.** Many new patches and views can ship as an extension instead of a change to the app. See [`Extensions/README.md`](Extensions/README.md).

## Before you start

**Small fixes:** open a pull request directly. A typo, a one-line bug fix and a stale doc are small.

**Larger changes:** a new feature, a new patch or view type, a document format change, or work across several modules. Consider opening an issue first to check the plan before you build it. Either way, say:

- what you want to change and why
- which spec section it comes from (for example "7.6 Real data and external systems"), or that it is outside the spec
- roughly how you would build it, and what you would leave out

Check the open issues and pull requests first, so you do not duplicate work already underway. The project moves fast.

## Set up

[`README.md`](README.md#build-from-source) lists the toolchain (macOS 27, Xcode 27 with its Metal Toolchain, XcodeGen) and [`AGENTS.md`](AGENTS.md#build-test-run) has every build command. The two you will use most:

```bash
./build-debug.sh --run    # build the Debug app and launch it
swift test                # all tests (Swift Testing)
```

In the simulator, the iPhone player runs only on an iPhone 18 Pro with iOS 27.2. Older iOS 27.0 simulators build it and then abort at launch. Build it whenever you touch code the player links ([`README.md#the-iphone-player`](README.md#the-iphone-player)): `swift test` never compiles its UIKit code. [`scripts/player-shots.sh`](scripts/player-shots.sh) renders its screens beside the Mac's.

`papertool` runs the same code without a window. It is a quick way to reproduce a bug or show a result, for example `swift run papertool viewer card out.png --tap 200,400`. When you try an extension with `papertool extension install`, pass `--extensions <folder>`. Without it, the command changes the extensions your own copy of the app has.

For editor and assistant UI work, skip a full rebuild on every tweak. `swift run papertool preview <dir> <scene…>` renders editor scenes to PNGs without opening a window. `./scripts/dev.sh --watch --scene <id>` rebuilds incrementally and reopens the same scene on save, and `./scripts/dev.sh --preview` refreshes the contact sheet; those two need Node.js 18 or later. See [`docs/fast-dev-loop.md`](docs/fast-dev-loop.md) for the scene list and opt-in hot reload. Run `swift test --filter <Suite>` while iterating, then run `swift test` once before you finish.

## Making a change

Read [`AGENTS.md`](AGENTS.md) first. These points, from it, `docs/` and past reviews, come up most:

- **Tests drive `Runtime` or `DocumentStore` directly.** A new patch, view property or store command gets a test. Keep each test deterministic and fast: main-actor tests run one at a time, and CI runs the whole suite with `--no-parallel`.
- **Run `RandomizedTests` with more seeds** after touching the model, the runtime or the store: `TANGO_RANDOM_SEEDS=2000 swift test --filter RandomizedTests`. If it finds something, pin it with a test in `HardeningTests`.
- **Keep docs true.** Update the matching file in [`docs/`](docs). When a feature lands, update [`docs/spec-status.md`](docs/spec-status.md). Add any new `papertool` command or flag to the list in [`AGENTS.md`](AGENTS.md).
- **Stay in scope.** Do not change behavior the pull request does not describe. Check the assistant's tools (`AssistantToolbox`) and the MCP server too: they call the same store commands people use.
- **Pin extension fixes.** A way an extension went wrong, or something a hostile one might try, gets a test in `ExtensionQATests` with the fix ([`docs/extensions.md`](docs/extensions.md)).
- **Gallery examples** follow [`docs/authoring-examples.md`](docs/authoring-examples.md): a `.tango` file made in tango, with a test that plays its hint and checks the result.

## Pull requests

Fork the repository, branch from `main`, and open the pull request against `main`. Keep each pull request focused, so it can be reviewed on its own.

**Title:** a plain sentence that says what changes. Examples from the history:

- "Drop or paste a picture on the patch graph to add an image view"
- "Keep a stale working observer from clearing a variation's overlay"

**Description:** a useful description covers (also in [`.github/pull_request_template.md`](.github/pull_request_template.md)):

```markdown
## What changed
What a person or an agent can now do and how to try it, the spec
section it comes from, and the docs you updated.

## Testing
What you ran and what you saw: swift test, more RandomizedTests seeds,
the player build, the Debug app. Then what you did not check, and why.
```

For a visible change, attach a screenshot. For editor UI changes, `papertool preview` saves the previous run under `<out>/.prev/` so `index.html` gives a before-and-after sheet. For motion or timing, attach a short recording (`papertool record` can make one). Attach review screenshots and recordings to the pull request; do not commit them.

**Before you ask for review:**

- [ ] `swift test` passes
- [ ] the iPhone player builds, if you touched code it links
- [ ] tests cover the change
- [ ] docs, `docs/spec-status.md` and `AGENTS.md` are updated where needed
- [ ] the branch merges cleanly with `main`

## CI

CI runs on pull requests, and by hand ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)). It runs `swift test` when `Sources/`, `Tests/`, `Extensions/`, `Package.swift`, `Package.resolved` or the workflow file changes. It builds the iPhone player when code the player links changes. A macOS job with nothing to do is skipped, and a skipped job counts as passed. A pull request that only changes `docs/` or the Markdown files at the top of the repository skips both macOS jobs.

For a pull request from an outside contributor, GitHub can wait for a maintainer to approve the CI run. Run the tests yourself before you open the pull request, so that run confirms what you already checked.

[`.github/workflows/claude-review.yml`](.github/workflows/claude-review.yml) runs Claude to review a pull request when it opens, reopens, is marked ready, or gets new commits. It skips drafts, and it runs only for branches in this repository or pull requests from a short allowlist of contributors in the workflow, so other fork pull requests get no automated review. Its comments are advisory. Keep a pull request in draft while you are still pushing so each push does not start a new review.

## Using coding agents

This project is built with coding agents, and you are welcome to use them. [`AGENTS.md`](AGENTS.md) is written for them; `CLAUDE.md` only imports it.

Before you open a pull request, read the whole diff and make sure you can explain it. Report only the checks you ran, and say what you did not verify.

## Reporting a bug

Search the open and closed issues first. Then open an issue with:

- your macOS version and your tango version (the About item in the app menu), or the commit if you built it
- the steps that cause it, what you expected, and what happened
- the smallest `.tango` document that shows it, zipped (a `.tango` document is a package), or a `papertool` command that does
- a screenshot or recording for anything visual
- for a crash, the crash report from Console

## License

tango is [MIT licensed](LICENSE). Contributions are accepted under the same license.
