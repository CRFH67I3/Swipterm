#!/usr/bin/env bash

set -euo pipefail

source .github/github.sh

calculate_version() {
  echo "previous_tag=$(git tag -l --format='%(objectname)' nightly)"
  go run ./internal/cmd/ci version
}

check_source() {
  if [ "$SOURCE" != "$(git rev-parse HEAD)" ] || ! git diff --quiet HEAD ||
    [ -n "$(git ls-files --others --exclude-standard -- Swipterm Swipterm.xcodeproj USBHelper CommandLineTool DarwinWorker XcodeAccounts internal)" ]; then
    echo "Commit changes before building a nightly release" >&2
    exit 1
  fi
}

SOURCE=$(git rev-parse HEAD)
if [ -z "${GITHUB_REPOSITORY:-}" ]; then
  GITHUB_REPOSITORY=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
  export GITHUB_REPOSITORY
fi

case "$1" in
  version)
    calculate_version
    exit
    ;;
  build)
    git fetch --tags origin main '+refs/tags/nightly*:refs/tags/nightly*'
    if [ "$SOURCE" != "$(git rev-parse origin/main)" ]; then
      echo "Build nightly from the current origin/main commit" >&2
      exit 1
    fi
    check_source
    declare app_changed version build_number previous_tag
    settings=$(calculate_version)
    while IFS= read -r setting; do
      declare "$setting"
    done <<< "$settings"
    mkdir -p build/nightly
    rm -f build/nightly/plan
    if [ "$app_changed" = true ]; then
      assets=$(git ls-tree -r "$SOURCE" -- Swipterm/Resources/AppIcon.icon Swipterm/Assets.xcassets Swipterm.xcodeproj/project.pbxproj | git hash-object --stdin)
      xcode=$(xcodebuild -version | tail -1 | awk '{print $NF}')
      make archive_nightly VERSION="$version" BUILD_NUMBER="$build_number" ASSETS_CAR="build/Assets-$xcode-$assets.car"
      check_source
    fi
    echo "$SOURCE $app_changed $previous_tag" > build/nightly/plan
    exit
    ;;
  upload)
    read -r SOURCE APP_CHANGED PREVIOUS_TAG < build/nightly/plan
    ;;
  publish)
    ;;
  *)
    exit 1
    ;;
esac

current=$(git ls-remote --refs origin refs/tags/nightly | cut -f 1)
if [ "$current" != "$PREVIOUS_TAG" ] && [ "$current" != "$SOURCE" ]; then
  echo "The nightly tag has moved to a different build" >&2
  exit 1
fi
if [ "$current" != "$SOURCE" ]; then
  retry git push --force-with-lease="refs/tags/nightly:$PREVIOUS_TAG" origin "$SOURCE:refs/tags/nightly"
  git tag -f nightly "$SOURCE"
fi
if [ "$APP_CHANGED" = false ]; then
  exit
fi

releases=$(retry gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100")
previous=$(jq -r '.[] | select(.tag_name == "nightly" and (.draft | not)) | .url' <<< "$releases")
digest=$(shasum -a 256 build/nightly/metadata.json)
if jq -e --arg url "$previous" --arg digest "sha256:${digest%% *}" \
  '.[] | select(.url == $url) | .assets[] | select(.name == "metadata.json" and .digest == $digest)' <<< "$releases" > /dev/null; then
  echo "Nightly already published"
  exit
fi
read -r draft target <<< "$(jq -r '.[] | select(.draft and .tag_name == "nightly-draft") | [.url, .target_commitish] | @tsv' <<< "$releases")"
if [ -n "$draft" ] && [ "$target" != "$SOURCE" ]; then
  retry delete "$draft"
  draft=
fi
if [ -z "$draft" ]; then
  stable=$(git tag -l --sort=version:refname | sed -nE '/^v[0-9]+\.[0-9]+\.[0-9]+$/p' | tail -1)
  notes=$(git log --format='* %s' "${stable:+$stable..}$SOURCE")
  draft=$(retry gh api "repos/$GITHUB_REPOSITORY/releases" -f tag_name=nightly-draft -f target_commitish="$SOURCE" \
    -F prerelease=true -F draft=true -f name="Nightly build" -f body="$notes" --jq .url)
fi
upload_assets "$draft" build/nightly/Swipterm.ipa build/nightly/Swipterm.tipa build/nightly/Swipterm-iphoneos-arm64.deb \
  build/nightly/Swipterm-iphoneos-arm64e.deb build/nightly/Swipterm-iOS.dSYMs.zip build/nightly/metadata.json
if [ "$(git ls-remote --refs origin refs/tags/nightly | cut -f 1)" != "$SOURCE" ]; then
  echo "The nightly tag changed during upload" >&2
  exit 1
fi
if [ -n "$previous" ]; then
  retry delete "$previous"
fi
retry gh api -X PATCH "$draft" -f tag_name=nightly -F draft=false --jq .html_url
