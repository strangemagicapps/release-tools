# Releasing an app with release-tools

This is the human explanation of how versions and builds move through the
system. If you're about to ship something, resubmit after a rejection, or
produce a one-off TestFlight build, read this first.

It covers every app that uses release-tools. `release.sh` below means the
copy in the app's submodule, usually `Scripts/release-tools/release.sh`;
run it from anywhere in the app's repository. Anything particular to one
app (its CloudKit history, extra CI scripts, TestFlight notes) lives in
that app's own docs.

## The shape of the problem

An App Store release involves three things that are easy to conflate:

1. **The version number** — e.g. `1.0.9`. This is what users see. It lives
   in `Version.xcconfig` and changes rarely.
2. **A build** — a compiled, signed archive uploaded to App Store Connect.
   You often produce several of these per version: a pre-submission check,
   the one you submit, maybe another after a rejection.
3. **Shipping** — the moment a particular version actually reaches users.

The old `release.sh` did all three in one command. That worked until a
submission got rejected, at which point the only way to produce a new
build was to bump the version — so `1.0.9` would silently become `1.0.10`
before it had ever reached a user. The fix is to let you do each step on
its own.

## The subcommands

All six live in `release.sh`. They're deliberately boring and
single-purpose.

### `release.sh bump [patch|minor|major]`

Says: "I've decided what the next version number is."

It calculates the new version (from your conventional commits, or from the
argument you pass), edits `Version.xcconfig`, writes the App Store release
notes into `release-notes/vX.Y.Z.md`, commits everything, and pushes to
`main`.

It does **not** produce a build. It does **not** create a git tag. Nothing
ships as a result of running this.

Run it when you genuinely want to start working toward a new version.

### `release.sh refresh-notes`

Says: "Just update the release notes — no archive."

It runs the same stale-notes check `archive` runs internally: regenerate
the App Store notes with `git-cliff`, compare against the committed
`release-notes/vX.Y.Z.md`, and — if they differ, whether because commits
landed after `bump` or because you've edited the notes by hand — show the
diff and prompt with three choices:

- **`r`** — refresh from `git-cliff`, overwriting the committed notes. This
  creates a `chore(release): refresh vX.Y.Z notes` commit and pushes to `main`.
- **`k`** — keep the committed notes and continue. Use this when you've
  polished the notes for readability and don't want them regenerated.
- **`a`** (or anything else, including a bare Enter) — abort, leaving the
  notes untouched.

If the notes are already current, it says so and exits. If no notes file
exists for the current version yet, it tells you to run `bump` first.

Refreshing commits and pushes to `main`, so `r` (and `--notes-file`)
only works with `main` checked out. On any other branch, or an old
`v`-tag checked out to rebuild it, choose `k` or abort.

It does **not** create any tag. It does **not** trigger a build.

Run it when late commits have landed, or when you've hand-edited the notes,
but you're not ready to archive — e.g. you want to review the notes in
isolation, or you want `archive` to run silently later (with no prompt)
because they're already reconciled.

### `release.sh check-schema`

Says: "Did I add any new `@Model` properties since the last shipped
version, and if so have I deployed them to CloudKit?"

It diffs the files named by `schema_paths` in `release.config` (for
example `MyApp/SwiftData/Schema/*.swift`) against the most recent
`v<version>` tag, parses out any newly-added `var <name>: <type>`
declarations inside `@Model` classes, and prints them as a CloudKit
dashboard checklist using the `CD_`-prefixed field names CloudKit
actually uses. If anything is listed, it prompts you to confirm you've
deployed the corresponding fields to the Production schema before it
exits cleanly. If nothing has changed, it says so and exits.

Why this matters: if Debug builds don't use CloudKit, SwiftData's
automatic schema discovery never populates the Development environment
either, so the schema has to be edited manually in the CloudKit dashboard
before deploying to Production. If a TestFlight build references a field
Production doesn't know about, `CKModifyRecordsOperation` is rejected
atomically and **all** iCloud sync silently breaks for every record
queued behind the failing batch.

Apps that don't sync SwiftData through CloudKit leave `schema_paths`
out of `release.config`; `check-schema` then says it isn't configured,
and `archive` skips it.

The check is advisory: you can answer "yes" and proceed even when the
script can't actually verify the dashboard state, because it can't —
CloudKit has no public API for schema reads or edits. The point is the
forcing function, not the verification.

`archive` runs the same check internally, so the standalone subcommand
is mostly useful when you want to inspect the list early (e.g. right
after a `bump`) without committing to an archive in the same breath.

It does **not** create any tag. It does **not** trigger a build.

### `release.sh archive`

Says: "Give me a submittable archive of what's on HEAD, right now, using
whatever version is currently in the file."

It creates a git tag named `build/<version>-<n>` (e.g. `build/1.0.9-2`)
on the current commit and pushes it. Xcode Cloud's App Store archive
workflow is configured to fire on `build/*` tags, so this is the signal
that starts a build. The build comes out with the `MARKETING_VERSION`
that was in `Version.xcconfig` on that commit, and a fresh
`CURRENT_PROJECT_VERSION` that Xcode Cloud assigns automatically.

It does **not** change the version in any file. You can run it as many
times as you want per version; the `-<n>` suffix auto-increments so each
tag is unique.

Before creating the build tag, `archive` regenerates the App Store notes
with `git-cliff` and compares them against the committed
`release-notes/vX.Y.Z.md`. If commits have landed since `bump` was run
the file will have drifted, and you'll see the diff and the same
`r`/`k`/`a` prompt as `refresh-notes`. Choosing `r` creates a
`chore(release): refresh vX.Y.Z notes` commit and pushes it, so the
archive tag lands on the refreshed commit; `k` keeps your edited notes. The check is skipped for versions that never had a notes file —
handy when rebuilding from an old tag.

After the notes check, `archive` also runs `check-schema` (see above) to
flag any new `@Model` stored properties added since the last shipped
v-tag. If any are listed, you'll be prompted to confirm you've already
deployed the corresponding `CD_`-prefixed fields to the CloudKit
Production schema before the archive proceeds. Answer no and the archive
aborts — fix the dashboard, re-run.

Run it whenever you want an archive — before submission, after a fix,
against an old tag, doesn't matter.

`archive` refuses to run on `main` if the current `MARKETING_VERSION`
has already shipped (a `vX.Y.Z` tag exists for it). That's a guard
against producing a build tag on a train Apple has closed; the fix is
to `bump` first. The guard only fires on `main` — if you've checked
out an old `v`-tag in detached HEAD and want to rebuild that version
(see "Rebuilding an older version" below), it lets you through.

### `release.sh internal`

Says: "Put what's on HEAD in front of internal testers."

It creates a tag named `internal/<date>.<n>` (e.g. `internal/2026-12-04.1`,
with `<n>` counting up through the day) on the current commit and pushes
it. Xcode Cloud's internal TestFlight workflow should fire on
`internal/*` tags. It lists the commits since the last `build/*` or
`internal/*` tag, so you can see what testers will get.

It does **not** change the version, check the release notes or need a
`bump` first: internal builds are dogfood, not submissions. It does run
`check-schema` first, because an internal build syncs with the same
CloudKit Production schema as any other TestFlight build. It works from
any branch, so you can hand testers a feature branch before it merges.

On Xcode Cloud, an internal build is treated like a build of a `main`
commit: once the current train has shipped, it gets the provisional
next-patch version (see "Between ship and the next bump").

### `release.sh ship`

Says: "The current version has actually shipped."

It creates a `v<version>` tag on HEAD and pushes it. That tag triggers
the app's `.github/workflows/release.yml`, which calls the reusable
workflow in release-tools to publish a GitHub Release with notes from
release-tools' `cliff.toml`. It's also the anchor `git-cliff` uses to decide what's
"unreleased" the next time you bump.

Run it once per version, after App Review has approved the build.

## Scenarios, end to end

### A normal release (happy path)

```
release.sh bump           # decide the next version
release.sh archive        # produce a build, upload to App Store Connect
# — attach the build in App Store Connect, submit for review —
# — Apple approves, build goes live —
release.sh ship           # mark it shipped, publish GitHub Release
```

### The first release

Before the first `ship` there are no `v` tags. A plain `bump` then
proposes `0.1.0` (`initial_tag` in the cliff configs), and `bump minor`
and the like count from the version already in `Version.xcconfig`
rather than from `0.0.0`. Either way the first notes cover the whole
history, so expect to cut them down (the `/release` skill does this).
`check-schema` has nothing to compare against until the first `v` tag,
so it reports that and moves on.

### A pre-submission TestFlight check

You're on `1.0.9` and you want a real archive on your phone before
committing to a submission.

```
release.sh archive
```

That's the whole thing. The archive goes to App Store Connect, you add
it to TestFlight, install it, kick the tyres. If it looks good, submit
it. If not, fix and archive again.

### Resubmitting after a rejection

Apple rejected your `1.0.9` submission. Fix the bug on `main`, then:

```
git commit -m "fix: whatever it was"
git push
release.sh archive
```

`Version.xcconfig` still says `1.0.9`, because `1.0.9` still hasn't
reached users and the number shouldn't move. Xcode Cloud produces a new
archive with marketing version `1.0.9` and a higher build number (Apple
only requires build numbers to be unique, not marketing versions). In
App Store Connect, swap the new build into the existing submission and
resubmit.

### A late commit between bump and archive

You bumped to `1.0.9` yesterday. Overnight another PR merged to `main`
(a fix, a small feature, whatever). You're now about to archive.

```
release.sh archive
```

`archive` will notice that `release-notes/v1.0.9.md` no longer matches
what `git-cliff` would produce for the current `main`, show you the
diff, and prompt. Choose `r` and it'll commit
`chore(release): refresh v1.0.9 notes`, push, and then proceed to tag
the new HEAD as the archive commit. The submittable build now contains
the late commit, and the release notes file on disk accurately
describes what's in it.

If you'd polished the notes by hand and want to keep them exactly as
committed, choose `k` instead — `archive` continues with your edited
notes and creates no refresh commit.

If you'd rather *not* include the late commit in this submission,
choose `a` to abort, then reset or revert on `main` before archiving
again.

### Rolling notes forward without archiving

You bumped to `1.0.9` yesterday. A `docs:` commit and a `[ci skip]`
tweak have landed since. You'd like the committed notes file to reflect
reality, but you're not ready to archive.

```
release.sh refresh-notes
```

If the committed notes differ, you'll see the diff and the
`r`/`k`/`a` prompt. Choosing `r` creates and pushes
`chore(release): refresh v1.0.9 notes`; after that, when you run
`release.sh archive`, the notes check sees matching content and
skips the prompt. If the notes were already fresh, `refresh-notes` tells
you so and exits.

### Rebuilding an older version

You've already bumped `main` to `1.0.9`, but you want one more `1.0.8`
build for TestFlight (say, to sanity-check behaviour before you commit
to shipping `1.0.9`).

```
git checkout v1.0.8
release.sh archive
```

That produces an archive with `MARKETING_VERSION = 1.0.8` — because
that's what the xcconfig said on the `v1.0.8` commit — and a fresh build
number. When you're done, `git checkout main` and carry on.

### Abandoning a version that never shipped

If `1.0.9` gets killed off for any reason and you decide to skip
straight to `1.0.10`, just `release.sh bump` again and carry
on. `1.0.9` won't have a `v1.0.9` tag (because you never ran `ship`), so
it stays visible only as a `chore(release): prepare v1.0.9` commit and
whatever `build/1.0.9-*` tags you produced. That's fine — the git
history tells the true story.

### Between ship and the next bump

You ran `ship` for `1.0.9`. The `v1.0.9` tag now exists, but you
haven't decided what the next train is yet — the answer depends on
what lands next. Meanwhile PRs are still merging into `main`, and
each merge should still produce an internal-TestFlight build for
dogfood.

`Version.xcconfig` is unchanged — it still reads `MARKETING_VERSION
= 1.0.9`. But Apple has closed `1.0.9` to new uploads, so a literal
`1.0.9` build would be rejected with `ITMS-90186`. To paper over the
gap, `ci_scripts/ci_post_clone.sh` notices the closed train (the
`v1.0.9` tag exists) and **provisionally** bumps the marketing
version to the next patch — `1.0.10` — for that build only. The CI
log prints a banner labelled "PROVISIONAL VERSION (not a semver
decision)" so it's obvious when this happens.

```
v1.0.9 ships          → release.sh ship       (creates v1.0.9 tag)
PR merges to main     → CI builds as 1.0.10 (provisional)  internal TF
PR merges to main     → CI builds as 1.0.10 (provisional)  internal TF
PR merges to main     → CI builds as 1.0.10 (provisional)  internal TF
You decide it's minor → release.sh bump minor  (sets 1.1.0 in xcconfig)
PR merges to main     → CI builds as 1.1.0  (no v1.1.0 tag → no provisional)  internal TF
release.sh archive → build/1.1.0-1, App Store as 1.1.0
```

The provisional `1.0.10` builds never become a public `1.0.10`
release — they're internal-only, distinguished by their unique
`$CI_BUILD_NUMBER`, and the `bump minor` jump straight to `1.1.0` is
unconstrained. If you'd rather *not* have a provisional patch
appearing on internal TestFlight at all between ship and bump,
`release.sh bump` immediately after `ship` will set the
real next version straight away — at the cost of having to pick
patch/minor/major before knowing what's actually in the train.

## How the app reads the version

The app target must take its version from `Version.xcconfig`: base the
target's Debug and Release configurations on it (Xcode: the project's
Info tab, Configurations), or include it from the target's own xcconfig.
The target must not set Marketing Version or Current Project Version
itself, because a target's own value beats the xcconfig's.

## How Xcode Cloud needs to be configured

The App Store archive workflow in Xcode Cloud must trigger on **Tag
changes** matching `build/*`. If it's still set to "File changes:
Version.xcconfig" (the old setup), then `release.sh archive`
will push a tag and nothing will happen.

This is a one-time UI change in App Store Connect → Xcode Cloud →
Workflows → (the archive workflow) → Start Conditions. It cannot be
scripted from the repo.

For `release.sh internal`, give the internal TestFlight workflow (if you
have one) a start condition of **Tag changes** matching `internal/*`,
alongside or instead of branch changes on `main`.

## How CI handles the version

`CFBundleShortVersionString` (the marketing version) must be one to
three period-separated integers. Apple's spec doesn't allow suffixes
like `1.0.9-rc1` or `1.0.9-interim-123` — App Store Connect rejects
anything else at upload. That format constraint is what shapes the
behaviour below.

**Build number.** `ci_scripts/ci_post_clone.sh` appends
`CURRENT_PROJECT_VERSION = $CI_BUILD_NUMBER` to `Version.xcconfig` on
every CI run. Build numbers always increase across runs, which is all
App Store Connect requires for resubmission.

**Marketing version on tag-triggered builds (`build/*`).** Used as
written from `Version.xcconfig`. If the train is closed (a matching
`v`-tag exists), the upload will fail with `ITMS-90186`. That's the
correct behaviour — those builds are deliberate submissions; the fix
is to run `bump` before pushing the build tag, not to paper over the
closed train. `release.sh archive` enforces this client-side
with the guard described above.

**Marketing version on main-commit and `internal/*` builds (internal
TestFlight).** If
a `vX.Y.Z` tag matching the current `MARKETING_VERSION` exists, the
CI script provisionally bumps the patch component for that build
only. The committed `Version.xcconfig` is unchanged. The CI log
prints a banner ("PROVISIONAL VERSION (not a semver decision)") to
make the placeholder nature visible. This is what lets the main →
internal TestFlight pipeline keep working between `ship` and the
next deliberate `bump` — see the "Between ship and the next bump"
scenario above.

**The `vX.Y.Z` tag is load-bearing.** CI reads it as the signal that
the train is closed. Don't push a `v`-tag manually — only
`release.sh ship` should create them, on a HEAD that
genuinely shipped. A premature `v`-tag will trigger phantom
provisional bumps on subsequent main builds.

## The bits you don't need to touch

- **`CURRENT_PROJECT_VERSION`** (the build number) — Xcode Cloud writes
  this at build time from `$CI_BUILD_NUMBER` via
  `ci_scripts/ci_post_clone.sh`. It increments automatically and is
  guaranteed unique across builds, which is all App Store Connect
  actually requires for resubmission.
- **`cliff.toml` / `cliff-appstore.toml`** — `git-cliff` configuration
  for release-note generation, shared in release-tools. `release.sh`
  passes them to `git-cliff`; don't run `git-cliff` by hand.
- **`release-notes/*.md`** — generated by `bump` and reconciled by
  `refresh-notes` or `archive` (both prompt with `r`/`k`/`a` when the
  committed file differs from `git-cliff` output). Editing them by hand to
  polish the App Store copy is fine: commit the edit, then answer `k`
  ("keep") at the prompt so your version is preserved instead of being
  regenerated.

## Scripted runs and the `/release` skill

Every subcommand takes `--dry-run`. For runs without a terminal there are
three more flags:

- **`--yes`** answers yes at every confirmation prompt. At the `r`/`k`/`a`
  notes prompt it chooses `r`, unless `--keep-notes` is given. It never
  confirms a CloudKit schema deploy: only a person can say the dashboard
  has been updated, so `archive --yes` stops at that checklist.
- **`--keep-notes`** chooses `k` at the notes prompt (`refresh-notes`,
  `archive`).
- **`--notes-file <path>`** commits that file as
  `release-notes/vX.Y.Z.md` in place of `git-cliff`'s output (`bump`,
  `refresh-notes`). Keep the file outside the repository.

Without them every prompt behaves as described above. With no terminal
and no `--yes`, a prompt fails with exit status 1.

The `/release` Claude Code skill uses these. `/release bump` runs the
dry run, proposes patch, minor or major with its reasons, rewrites
`git-cliff`'s App Store draft in the app's `notes_voice` (from
`release.config`), and shows you the result. Only once you approve does
it run `release.sh bump <level> --yes --notes-file <file>`.
`/release refresh-notes`, `/release archive` (which passes
`--keep-notes`, so polished notes survive) and `/release ship` work the
same way. The skill never tags, commits or pushes by itself.

## The rules of thumb

- `Version.xcconfig` holds "the version we're currently working toward."
  It moves only when you run `bump`.
- A `v<version>` tag exists only for versions that actually shipped.
- A `build/<version>-<n>` tag exists for every archive you asked Xcode
  Cloud to produce. They're cheap; create them freely.
- Apple only cares that build numbers are unique. Marketing versions
  are allowed to repeat across uploads *within an open train*. Once a
  train has shipped (its `v`-tag exists) Apple closes it, and the next
  upload needs a higher marketing version. If you're ever tempted to
  bump the marketing version just to get a new build out, don't —
  archive instead.
- Internal TestFlight builds on `main` may show a higher patch version
  than `Version.xcconfig` says, once the current train has shipped.
  That's a placeholder CI uses because Apple's
  `CFBundleShortVersionString` format won't accept a `-interim`
  suffix; it isn't a commitment to the next version's semver. The
  committed `Version.xcconfig` is unchanged, and the next deliberate
  `bump` decides patch / minor / major freely.
