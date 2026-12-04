#!/bin/bash
# Xcode Cloud runs this after cloning. The work is shared: see
# Scripts/release-tools/ci_scripts/ci_post_clone.sh.
set -e
if [ -z "$CI_BUILD_NUMBER" ]; then exit 0; fi
TOOLS="$CI_PRIMARY_REPOSITORY_PATH/Scripts/release-tools"
if [ ! -f "$TOOLS/ci_scripts/ci_post_clone.sh" ]; then
    git -C "$CI_PRIMARY_REPOSITORY_PATH" submodule update --init
fi
exec "$TOOLS/ci_scripts/ci_post_clone.sh"
