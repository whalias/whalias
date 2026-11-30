#!/bin/sh
# Publish a macOS release from a clean main branch.
#
#   sh release.sh              publish the version already in Info.plist
#   sh release.sh 0.2.0        set that version, then publish
#   sh release.sh patch        0.1.0 -> 0.1.1, then publish
#   sh release.sh minor        0.1.0 -> 0.2.0
#   sh release.sh major        0.1.0 -> 1.0.0
#   sh release.sh 0.1.0 --yes  skip the confirmation prompt
#
# Commit and push main before the first run. This script then rebuilds the
# controller image, pins its digest, builds the disk image, commits that
# release, tags it, pushes, creates the GitHub release, and updates
# github.com/whalias/homebrew-tap. It does not install Whalias.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin
export PATH
LC_ALL=C
export LC_ALL

repo=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
cd "$repo"

plist="$repo/app/macos/Support/Info.plist"
paths="$repo/app/macos/Sources/Whalias/Paths.swift"
cask="$repo/packaging/homebrew/Casks/whalias.rb"
changelog="$repo/CHANGELOG.md"
readme="$repo/README.md"
install_html="$repo/site/install.html"
site_js="$repo/site/assets/site.js"
image=docker.io/whalias/whalias
tap_url=https://github.com/whalias/homebrew-tap.git
tap=${WHALIAS_TAP:-"$repo/../homebrew-tap"}

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

usage() {
	die "usage: sh release.sh [version|patch|minor|major] [--yes]"
}

yes=0
requested=
for arg in "$@"; do
	case "$arg" in
	--yes) yes=1 ;;
	-h | --help) usage ;;
	patch | minor | major) requested=$arg ;;
	[0-9]*.[0-9]*.[0-9]*) requested=$arg ;;
	*) usage ;;
	esac
done

current=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
case "$current" in
*.*.*) ;;
*) die "Info.plist version $current is not major.minor.patch" ;;
esac

bump() {
	major=${1%%.*}
	rest=${1#*.}
	minor=${rest%%.*}
	patch=${rest#*.}
	case "$2" in
	patch) patch=$((patch + 1)) ;;
	minor) minor=$((minor + 1)); patch=0 ;;
	major) major=$((major + 1)); minor=0; patch=0 ;;
	esac
	printf '%s.%s.%s\n' "$major" "$minor" "$patch"
}

if [ -z "$requested" ] || [ "$requested" = "$current" ]; then
	version=$current
else
	case "$requested" in
	patch | minor | major) version=$(bump "$current" "$requested") ;;
	*) version=$requested ;;
	esac
fi
case "$version" in
[0-9]*.[0-9]*.[0-9]*) ;;
*) die "version $version is not major.minor.patch" ;;
esac

branch=$(/usr/bin/git branch --show-current)
[ "$branch" = main ] || die "release.sh runs from main. This branch is ${branch:-detached}."
[ -z "$(/usr/bin/git status --porcelain)" ] || die "Commit or stash the current changes first. release.sh starts from a clean tree and makes the release commit itself."
/usr/bin/git rev-parse -q --verify "refs/tags/v$version" >/dev/null && die "Tag v$version already exists."
/usr/bin/git remote get-url origin >/dev/null 2>&1 || die "origin is not set."

printf '%s\n' "Release $version."
printf '%s\n' "This rebuilds and pushes $image:$version, commits the digest and the cask, tags v$version, pushes main, creates the GitHub release, and updates whalias/homebrew-tap."
if [ "$yes" -ne 1 ]; then
	printf '%s' "Type yes to continue: "
	read -r answer
	[ "$answer" = yes ] || die "Stopped."
fi

if [ "$version" != "$current" ]; then
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((build + 1))" "$plist"
fi

today=$(/bin/date '+%Y-%m-%d')
/usr/bin/python3 - "$changelog" "$version" "$today" <<'PY'
import pathlib, sys
path, version, today = sys.argv[1:]
text = pathlib.Path(path).read_text()
if f"## {version} " in text or f"## {version}\n" in text:
    sys.exit(0)
heading = f"## {version} - {today}\n\nRelease {version}.\n\n"
marker = "# Changelog\n"
if not text.startswith(marker):
    raise SystemExit("CHANGELOG.md does not start with a Changelog heading")
pathlib.Path(path).write_text(marker + "\n" + heading + text[len(marker):].lstrip("\n"))
PY

printf '%s\n' "Running tests."
go test ./...
/bin/sh host/macos/wgselect_test.sh
/bin/sh app/macos/scripts/bootstrap_test.sh

printf '%s\n' "Building $image:$version."
docker build --platform linux/arm64 --build-arg VERSION="$version" \
	-t "$image:$version" -t "$image:latest" "$repo"
docker push "$image:$version"
docker push "$image:latest"
digest=$(docker buildx imagetools inspect "$image:$version" | /usr/bin/awk '/^Digest:/ { print $2; exit }')
case "$digest" in
sha256:[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
*) die "Could not read the image digest ($digest)." ;;
esac
hex=${digest#sha256:}
[ "${#hex}" -eq 64 ] || die "Image digest is the wrong length ($digest)."
printf '%s\n' "Pinned digest $digest."

/usr/bin/python3 - "$paths" "$version" "$digest" <<'PY'
import pathlib, re, sys
path, version, digest = sys.argv[1:]
file = pathlib.Path(path)
text = file.read_text()
new, n = re.subn(r'static let digest = "sha256:[0-9a-f]+"', f'static let digest = "{digest}"', text, count=1)
if n != 1:
    raise SystemExit("Paths.swift has no digest line")
new, n = re.subn(r"Tag [0-9]+\.[0-9]+\.[0-9]+", f"Tag {version}", new, count=1)
if n != 1:
    raise SystemExit("Paths.swift has no tag comment")
file.write_text(new)
PY

/bin/sh app/macos/package-dmg.sh
dmg="$repo/app/macos/.build/Whalias-${version}-arm64.dmg"
[ -f "$dmg" ] || die "Disk image was not built at $dmg."
sha=$(/usr/bin/shasum -a 256 "$dmg" | /usr/bin/awk '{ print $1 }')
[ "${#sha}" -eq 64 ] || die "Could not hash the disk image."

/usr/bin/python3 - "$cask" "$version" "$sha" <<'PY'
import pathlib, re, sys
path, version, sha = sys.argv[1:]
file = pathlib.Path(path)
text = file.read_text()
text, n = re.subn(r'version "[^"]+"', f'version "{version}"', text, count=1)
if n != 1:
    raise SystemExit("cask has no version")
text, n = re.subn(r'sha256 "[0-9a-f]+"', f'sha256 "{sha}"', text, count=1)
if n != 1:
    raise SystemExit("cask has no sha256")
file.write_text(text)
PY

/usr/bin/python3 - "$readme" "$install_html" "$site_js" <<'PY'
import pathlib, sys
readme, install, site_js = map(pathlib.Path, sys.argv[1:])

text = readme.read_text()
old = """## Homebrew

> [!CAUTION]
> **This is not set up yet and will not work.**

```bash
brew install --cask whalias/tap/whalias
```
"""
new = """## Homebrew

```bash
brew install --cask whalias/tap/whalias
```
"""
if old in text:
    readme.write_text(text.replace(old, new, 1))
elif new not in text:
    raise SystemExit("README.md no longer has the Homebrew caution this script replaces")

page = install.read_text()
start = page.find('<h2 id="install-homebrew">')
end = page.find('<h2 id="first-launch-setup">')
if start < 0 or end < 0 or end < start:
    raise SystemExit("install.html Homebrew section was not found")
block = """<h2 id="install-homebrew">Homebrew</h2>
          <p>
            Homebrew puts Whalias in the Applications folder. Open it and click <strong>Install</strong>, the same as the steps above.
          </p>
          <div class="code-block">
            <div class="code-header">
              <span class="code-lang">sh</span>
              <button type="button" class="copy-btn" data-copy>Copy</button>
            </div>
            <pre><code>brew install --cask whalias/tap/whalias</code></pre>
          </div>

          """
install.write_text(page[:start] + block + page[end:])

js = site_js.read_text()
old = """      title: 'Homebrew (coming soon)',
      page: 'Install',
      href: './install.html#install-homebrew',
      keywords: 'homebrew brew cask tap coming soon',
      desc: 'A Homebrew cask is on the way. Install Whalias.dmg from GitHub Releases for now.'"""
new = """      title: 'Homebrew',
      page: 'Install',
      href: './install.html#install-homebrew',
      keywords: 'homebrew brew cask tap install',
      desc: 'Install Whalias with brew install --cask whalias/tap/whalias.'"""
if old in js:
    site_js.write_text(js.replace(old, new, 1))
elif new not in js:
    raise SystemExit("site.js no longer has the Homebrew search entry this script replaces")
PY

/usr/bin/git add -- "$plist" "$paths" "$cask" "$changelog" "$readme" "$install_html" "$site_js"
names=$(/usr/bin/git diff --cached --name-only)
printf '%s\n' "$names" | /usr/bin/grep -E '(^|/)\.env($|.)|\.pem$|credentials|id_rsa' && die "Refusing to commit a file that looks like a secret."
/usr/bin/git commit -m "$(printf '%s\n' "Release $version." "")"
/usr/bin/git tag -a "v$version" -m "Whalias $version"

printf '%s\n' "Pushing main and v$version."
/usr/bin/git push origin HEAD
/usr/bin/git push origin "v$version"

notes=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/whalias-notes.XXXXXX")
trap '/bin/rm -f "$notes"' EXIT
/bin/cat >"$notes" <<EOF
This app is unsigned. Open the disk image, drag Whalias to Applications, and open it. If macOS blocks it, go to System Settings, Privacy & Security, and choose Open Anyway. When that button is unavailable, run this on the copy in Applications, then open it from there:

    sudo xattr -dr com.apple.quarantine /Applications/Whalias.app

The first launch asks for your password once. Leave the image source on Docker Hub.
EOF
gh release create "v$version" "$dmg" --title "Whalias $version" --notes-file "$notes"

if [ ! -d "$tap/.git" ]; then
	/usr/bin/git clone "$tap_url" "$tap"
fi
/bin/mkdir -p "$tap/Casks"
/bin/cp "$cask" "$tap/Casks/whalias.rb"
if [ ! -f "$tap/README.md" ]; then
	/bin/cat >"$tap/README.md" <<'EOF'
# Whalias

```bash
brew install --cask whalias/tap/whalias
```

The cask installs Whalias.app. The first launch asks for your password once.
EOF
fi
(
	cd "$tap"
	/usr/bin/git add -- Casks/whalias.rb README.md
	if [ -n "$(/usr/bin/git status --porcelain)" ]; then
		/usr/bin/git commit -m "$(printf '%s\n' "Whalias $version." "")"
	fi
	/usr/bin/git branch -M main
	/usr/bin/git push -u origin main
)
printf '%s\n' "Released v$version. Disk image: $dmg"
printf '%s\n' "Homebrew: brew install --cask whalias/tap/whalias"
