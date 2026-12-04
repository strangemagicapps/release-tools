# release-tools

Shared release tooling for Strange Magic apps: version bumps, git-cliff
release notes, archive and ship tags, and a Claude Code skill that
drives them.

## Contents

| File | Purpose |
|---|---|
| `release.sh` | The `bump`, `refresh-notes`, `check-schema`, `archive` and `ship` subcommands |
| `cliff.toml` | git-cliff config for GitHub release notes |
| `cliff-appstore.toml` | git-cliff config for App Store notes (`release-notes/vX.Y.Z.md`) |
| `release.config.example` | The per-app settings `release.sh` and the skill read |
| `skills/release/` | The `/release` Claude Code skill |

## Using it in an app

1. Add this repository as a submodule:

   ```sh
   git submodule add https://github.com/strangemagicapps/release-tools Scripts/release-tools
   ```

2. Copy `release.config.example` to the app's root as `release.config`
   and set `app_name`, plus `notes_voice`, and `schema_paths` and
   `cloudkit_container` if the app syncs SwiftData through CloudKit.
3. Keep `Version.xcconfig`, with a `MARKETING_VERSION = x.y.z` line, at
   the app's root.
4. Link the skill into the app's project skills, and commit the link:

   ```sh
   mkdir -p .claude/skills
   ln -s ../../Scripts/release-tools/skills/release .claude/skills/release
   git add .claude/skills/release
   ```

5. Run the script from anywhere in the app's repository:

   ```sh
   Scripts/release-tools/release.sh bump --dry-run
   ```

`release.sh` finds the git-cliff configs beside itself, so the app needs
no copies of its own. It needs `git-cliff` (`brew install git-cliff`).

### On a fresh clone

Run `git submodule update --init` (or clone with
`--recurse-submodules`). Until the submodule is checked out the skill
link points at nothing and `/release` doesn't appear. Nothing else is
needed: Claude Code loads project skills from `.claude/skills/` once
the folder is trusted.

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

`/release bump`, `/release refresh-notes`, `/release archive` and
`/release ship` (or plain `/release` to see where things stand). The
skill runs the step with `--dry-run`, proposes a bump level with its
reasons, rewrites git-cliff's App Store draft in the app's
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
