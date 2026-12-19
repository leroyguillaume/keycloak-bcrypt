#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/release.sh app (<version> | --major | --minor | --patch) [--dry-run]

Bump the provider version in build.gradle.kts and the README, commit, create
the annotated v<version> tag, then ask before pushing. Pushing the tag runs
the release workflow, which publishes the jar and the image.

--major, --minor and --patch increment the version in build.gradle.kts; a
prerelease (1.8.0-rc1) is only cut with an explicit version.

Examples:
  scripts/release.sh app 1.8.0
  scripts/release.sh app --minor
  scripts/release.sh app 1.8.0-rc1
  scripts/release.sh app --patch --dry-run
USAGE
}

die() {
  echo "error: $*" >&2
  exit 1
}

usage_error() {
  echo "error: $*" >&2
  usage >&2
  exit 1
}

[ $# -gt 0 ] || usage_error "missing the artefact to release"
case "$1" in
  -h | --help)
    usage
    exit 0
    ;;
  app) ;;
  chart) die "this repository has no chart: release app" ;;
  *) usage_error "unknown artefact $1: expected app" ;;
esac
shift

dry_run=false
version=""
bump=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --dry-run) dry_run=true ;;
    --major | --minor | --patch)
      [ -z "$bump$version" ] || usage_error "give one version or one bump flag"
      bump="${1#--}"
      ;;
    -*) usage_error "unknown option $1" ;;
    *)
      [ -z "$bump$version" ] || usage_error "give one version or one bump flag"
      version="$1"
      ;;
  esac
  shift
done

[ -n "$bump$version" ] || usage_error "missing the version or bump flag"

cd "$(git rev-parse --show-toplevel)"

current="$(sed -n 's/^version = "\(.*\)"$/\1/p' build.gradle.kts)"
[ -n "$current" ] || die "no version found in build.gradle.kts"

if [ -n "$bump" ]; then
  [[ "$current" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] ||
    die "build.gradle.kts is at ${current}, not a stable version: give the version to release"
  major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
  case "$bump" in
    major) version="$((major + 1)).0.0" ;;
    minor) version="${major}.$((minor + 1)).0" ;;
    patch) version="${major}.${minor}.$((patch + 1))" ;;
  esac
fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "$version is not a semver version"

branch="master"
tag="v${version}"
keycloak="$(sed -n 's/^ARG KEYCLOAK_IMAGE=[^:]*:\([^@]*\).*$/\1/p' Dockerfile)"
stable=true
[[ "$version" == *-* ]] && stable=false

if $dry_run; then
  echo "artefact: app"
  echo "version:  ${current} -> ${version}"
  echo "commit:   release ${version}"
  echo "tag:      ${tag}"
  if $stable; then
    echo "README:   jar ${version}, image ${keycloak}_${version}"
  fi
  exit 0
fi

[ -z "$(git status --porcelain)" ] || die "the working tree is not clean"
[ "$(git rev-parse --abbrev-ref HEAD)" = "$branch" ] || die "releases are cut from ${branch}"
git fetch --quiet --tags origin "$branch"
[ "$(git rev-list --count "HEAD..origin/${branch}")" = 0 ] || die "${branch} is behind origin: pull first"
! git rev-parse --quiet --verify "refs/tags/${tag}" >/dev/null || die "tag ${tag} already exists"

sed -i.bak "s/^version = \".*\"$/version = \"${version}\"/" build.gradle.kts
rm build.gradle.kts.bak
if $stable; then
  sed -i.bak -E \
    -e "s#releases/download/v[0-9][^/]*/keycloak-bcrypt-[^/ ]+\.jar#releases/download/${tag}/keycloak-bcrypt-${version}.jar#g" \
    -e "s#keycloak-bcrypt-[0-9][0-9A-Za-z.-]*\.jar#keycloak-bcrypt-${version}.jar#g" \
    -e "s#(keycloak-bcrypt):[0-9][0-9.]*_[0-9][0-9A-Za-z.-]*#\1:${keycloak}_${version}#g" \
    README.md
  rm README.md.bak
fi

git commit --quiet --all --message "release ${version}"
git tag --annotate "$tag" --message "$tag"
echo "committed and tagged ${tag}"

push="git push --atomic origin ${branch} ${tag}"
if [ ! -t 0 ]; then
  echo "no terminal: not pushing. Publish with: ${push}"
  exit 0
fi
printf 'push %s and %s to origin? this publishes the release. [y/N] ' "$branch" "$tag"
read -r reply
case "$reply" in
  y | Y | yes) $push ;;
  *) echo "not pushed. Publish later with: ${push}" ;;
esac
