# release-tools

Shared release tooling for Strange Magic apps: version bumps, git-cliff
release notes, archive and ship tags, and a Claude Code skill that
drives them.

## Contents

| File | Purpose |
|---|---|
| `release.sh` | The `bump`, `refresh-notes`, `check-schema`, `archive`, `internal` and `ship` subcommands |
| `cliff.toml` | git-cliff config for GitHub release notes |
| `cliff-appstore.toml` | git-cliff config for App Store notes (`release-notes/vX.Y.Z.md`) |
| `ci_scripts/ci_post_clone.sh` | Xcode Cloud post-clone step: build number, and a provisional version between `ship` and the next `bump` |
| `.github/workflows/release.yml` | Reusable workflow: publishes a GitHub Release for a `v*` tag |
| `skills/release/` | The `/release` Claude Code skill |
| `templates/` | The per-app files to copy into an app |
| `release.config.example` | The per-app settings `release.sh` and the skill read |
| `RELEASING.md` | How versions, builds and tags move, with worked examples |

## Using it in an app

An app keeps the submodule and four small files. Run these from the
app's repository root.

1. **Add the submodule**, pinned to a release tag:

   ```sh
   git submodule add https://github.com/strangemagicapps/release-tools Scripts/release-tools
   git -C Scripts/release-tools checkout v1
   ```

2. **`release.config`**: copy `Scripts/release-tools/release.config.example`
   to the root and set `app_name` and `notes_voice`, plus `schema_paths`
   and `cloudkit_container` if the app syncs SwiftData through CloudKit.
3. **`.github/workflows/release.yml`**: copy
   `Scripts/release-tools/templates/release.yml`. It calls the reusable
   workflow here, pinned to `@v1`, whenever a `v*` tag is pushed.
4. **`ci_scripts/ci_post_clone.sh`**: copy
   `Scripts/release-tools/templates/ci_post_clone.sh` and keep it
   executable. Xcode Cloud only runs a script at that path, so the stub
   hands over to the shared one. An app can keep its own other
   `ci_scripts/` files (such as `ci_post_xcodebuild.sh`) alongside.
5. **The `/release` skill**: link it into the project's skills.

   ```sh
   mkdir -p .claude/skills
   ln -s ../../Scripts/release-tools/skills/release .claude/skills/release
   ```

6. **Remove the old copies**: `Scripts/release.sh`, `cliff.toml` and
   `cliff-appstore.toml` at the root. Keep `Version.xcconfig`, with its
   `MARKETING_VERSION = x.y.z` line, at the root, and keep
   `release-notes/`.
7. **Point the app's docs here**: the app's `RELEASING.md` (or its
   CLAUDE.md) should say releases run through
   `Scripts/release-tools/release.sh` and link to `RELEASING.md` here,
   keeping only what is particular to the app.
8. Commit, then check: `Scripts/release-tools/release.sh bump --dry-run`.

`release.sh` finds the git-cliff configs beside itself, so the app needs
no copies of its own. It needs `git-cliff` (`brew install git-cliff`).

### On a fresh clone

Clone with `--recurse-submodules`, or run `git submodule update --init`
afterwards. Until the submodule is checked out, `release.sh` is missing
and the skill link points at nothing. Nothing else is needed: Claude
Code loads project skills from `.claude/skills/` once the folder is
trusted. On Xcode Cloud, the post-clone stub runs
`git submodule update --init` itself if the submodule isn't there yet.

### Updating the pin

The submodule commit pins `release.sh`, the cliff configs, the
post-clone script and the skill; the `@v1` in `release.yml` pins the
workflow. To move to a newer release:

```sh
git -C Scripts/release-tools fetch --tags --force
git -C Scripts/release-tools checkout v1.2.0   # or the moving v1 tag
git add Scripts/release-tools
git commit -m "chore: update release-tools to v1.2.0"
```

A new major version (`v2`) also means changing `@v1` in
`.github/workflows/release.yml`.

`--force` matters: the moving `v1` tag changes with each release, and
without it git refuses to update a clone's old copy ("would clobber
existing tag"). The same error stops a plain `git pull` in the app
while the pull fetches the submodule; fix it with the `fetch` line
above, then pull again.

### Versioning this repository

Each release gets a full tag (`v1.0.0`, `v1.1.0`, ...) and moves the
major tag (`v1`) to it, so `@v1` picks up compatible changes. A change
an app must act on, such as a new required `release.config` key or a
renamed file, needs a new major version.

## Scripted runs

Every subcommand takes `--dry-run`. For runs without a terminal:

| Flag | Effect |
|---|---|
| `--yes` | Answers yes at every confirmation prompt; at the notes prompt it refreshes, unless `--keep-notes` is given. It never confirms a CloudKit schema deploy. |
| `--keep-notes` | Keeps the committed notes at the refresh/keep/abort prompt (`refresh-notes`, `archive`). |
| `--notes-file <path>` | Commits this file as `release-notes/vX.Y.Z.md` in place of git-cliff's output (`bump`, `refresh-notes`). It must sit outside the repository. |

Without them every prompt behaves as before. A prompt with no terminal
and no `--yes` fails with exit status 1.

## The `/release` skill

`/release bump`, `/release refresh-notes`, `/release archive`, `/release
internal` and `/release ship` (or plain `/release` to see where things
stand). The skill runs the step with `--dry-run`, proposes a bump level
with its reasons, rewrites git-cliff's App Store draft in the app's
`notes_voice`, shows what it changed, and only after approval calls
`release.sh` with `--yes` (and `--notes-file`). It never tags, commits
or pushes by itself, and stops at a CloudKit schema checklist. It runs
only when asked (`disable-model-invocation`).

### Why a symlink, not a plugin

A plugin marketplace was the first plan. Tested with Claude Code
2.1.332:

- **A relative marketplace `path` in committed settings** doesn't
  register the marketplace on its own (headless, or through
  `claude plugin install`), and `claude plugin marketplace add`
  writes an absolute path, which can't be committed.
- **Adding it per clone at local scope** loads the plugin in place
  from the submodule, with no install step. But marketplaces are
  registered per user by name, so with two apps on one Mac the last
  `add` wins: Impresario's session loaded CritiCal's submodule, and
  its `release.sh`.
- **Installing** it instead copies it into
  `~/.claude/plugins/cache`, which drifts from the submodule.

A symlinked project skill has none of these problems: it loads from
each app's own submodule commit, needs no per-user setup, and updates
when the submodule does.

CI runs `shellcheck release.sh` and `claude plugin validate skills --strict`.
