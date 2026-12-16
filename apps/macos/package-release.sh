#!/bin/sh
set -eu

cd "$(dirname "$0")/../.."
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"

case "${1:-}" in
    "")
        identity=-
        timestamp=--timestamp=none
        suffix=-local-test
        if [ -n "${AIDLC_RELEASE_TAG:-}" ]; then suffix=-adhoc; fi
        ;;
    --distribute)
        identity=${MACOS_DEVELOPER_ID:?Set MACOS_DEVELOPER_ID to the Developer ID Application certificate name.}
        profile=${MACOS_NOTARY_PROFILE:?Set MACOS_NOTARY_PROFILE to your notarytool Keychain profile.}
        if ! security find-identity -v -p codesigning |
            awk -F '"' -v name="$identity" '$2 == name && $2 ~ /^Developer ID Application: / { valid = 1 } END { exit !valid }'; then
            echo "The requested Developer ID Application identity is unavailable in the Keychain." >&2
            exit 1
        fi
        timestamp=--timestamp
        suffix=
        ;;
    *) echo "Usage: $0 [--distribute]" >&2; exit 2 ;;
esac

output="$PWD/.build/distribution"
mkdir -p "$output"
work=$(mktemp -d "$output/package.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

xcodebuild -project apps/macos/AIDLC.xcodeproj -scheme AIDLC \
    -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$output/xcode" \
    ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- build

built_app="$output/xcode/Build/Products/Release/AIDLC.app"
mkdir "$work/image"
app="$work/image/AI-DLC Harness.app"
ditto "$built_app" "$app"
cp LICENSE "$app/Contents/Resources/LICENSE"
ln -s /Applications "$work/image/Applications"

plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")
tag=${AIDLC_RELEASE_TAG:-v$version}
if ! printf '%s\n' "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[1-9][0-9]*)?$' ||
   [ "${tag%%-rc.*}" != "v$version" ]; then
    printf 'Release tag %s does not match app version %s.\n' "$tag" "$version" >&2
    exit 1
fi
icon=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIconFile' "$plist")
test -f "$app/Contents/Resources/${icon%.icns}.icns"
helper="$app/Contents/MacOS/aidlc-cli"
for executable in "$app/Contents/MacOS/AIDLC" "$helper"; do
    architectures=$(xcrun lipo -archs "$executable")
    for arch in arm64 x86_64; do
        if ! printf '%s\n' "$architectures" | grep -Eq "(^|[[:space:]])$arch([[:space:]]|$)"; then
            printf 'Missing %s architecture in %s.\n' "$arch" "$executable" >&2
            exit 1
        fi
    done
done

notices="$app/Contents/Resources/Third-Party Notices"
mkdir -p "$notices/Go" "$notices/AWS AI-DLC"
goroot=$(go env GOROOT)
for notice in LICENSE PATENTS; do
    source="$goroot/$notice"
    if [ ! -f "$source" ]; then source="$goroot/../$notice"; fi
    cp "$source" "$notices/Go/"
done
cp internal/workflow/assets/aws/LICENSE internal/workflow/assets/aws-source.json "$notices/AWS AI-DLC/"
for arch in arm64 amd64; do
    GOOS=darwin GOARCH="$arch" CGO_ENABLED=0 go list -deps \
        -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Dir}}{{end}}{{end}}' ./cmd/aidlc > "$work/deps-$arch"
done
LC_ALL=C sort -u "$work/deps-arm64" "$work/deps-amd64" > "$work/dependencies"
tab=$(printf '\t')
while IFS="$tab" read -r module directory; do
    [ -n "$module" ] || continue
    destination="$notices/$module"
    mkdir -p "$destination"
    for notice in "$directory"/LICENSE* "$directory"/NOTICE* "$directory"/COPYING* "$directory"/PATENTS; do
        if [ -f "$notice" ]; then cp "$notice" "$destination/"; fi
    done
done < "$work/dependencies"

codesign --force --sign "$identity" "$timestamp" --options runtime "$helper"
codesign --force --sign "$identity" "$timestamp" --options runtime \
    --entitlements apps/macos/distribution.entitlements "$app"
codesign --verify --deep --strict --all-architectures "$app"

filename="AI-DLC-Harness-$tag-macOS$suffix.dmg"
dmg="$work/$filename"
hdiutil create -volname 'AI-DLC Harness' -srcfolder "$work/image" -format UDZO "$dmg"
if [ "$identity" != "-" ]; then
    codesign --sign "$identity" --timestamp "$dmg"
    set -- --keychain-profile "$profile"
    if [ -n "${MACOS_NOTARY_KEYCHAIN:-}" ]; then
        set -- "$@" --keychain "$MACOS_NOTARY_KEYCHAIN"
    fi
    xcrun notarytool submit "$dmg" "$@" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
hdiutil verify "$dmg"
(cd "$work" && shasum -a 256 "$filename" > "$filename.sha256")
mv -f "$work/$filename" "$work/$filename.sha256" "$output/"
printf 'Created %s/%s\n' "$output" "$filename"
