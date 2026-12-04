# release-tools

Shared release tooling for Strange Magic apps: version bumps, git-cliff
release notes, archive and ship tags.

## Contents

| File | Purpose |
|---|---|
| `release.sh` | The `bump`, `refresh-notes`, `check-schema`, `archive` and `ship` subcommands |
| `cliff.toml` | git-cliff config for GitHub release notes |
| `cliff-appstore.toml` | git-cliff config for App Store notes (`release-notes/vX.Y.Z.md`) |
| `release.config.example` | The per-app settings `release.sh` reads |

## Using it in an app

1. Add this repository as a submodule:

   ```sh
   git submodule add https://github.com/strangemagicapps/release-tools Scripts/release-tools
   ```

2. Copy `release.config.example` to the app's root as `release.config`
   and set `app_name` (plus `schema_paths` and `cloudkit_container` if
   the app syncs SwiftData through CloudKit).
3. Keep `Version.xcconfig`, with a `MARKETING_VERSION = x.y.z` line, at
   the app's root.
4. Run the script from anywhere in the app's repository:

   ```sh
   Scripts/release-tools/release.sh bump --dry-run
   ```

`release.sh` finds the git-cliff configs beside itself, so the app needs
no copies of its own. It needs `git-cliff` (`brew install git-cliff`).
