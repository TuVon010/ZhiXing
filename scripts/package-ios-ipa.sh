#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'Usage: bash scripts/package-ios-ipa.sh <major.minor.patch> <output-directory>\n' >&2
    exit 2
fi

version=$1
repo=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$2"
output=$(cd "$2" && pwd)
staging=$(mktemp -d "${TMPDIR:-/tmp}/zhixing-ipa.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT

xcodebuild -quiet -project "$repo/ios/ZhiXing.xcodeproj" -scheme ZhiXing \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$staging/derived" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO ENABLE_DEBUG_DYLIB=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= \
    "MARKETING_VERSION=$version" build

mkdir -p "$staging/Payload"
app="$staging/Payload/ZhiXing.app"
ditto --norsrc "$staging/derived/Build/Products/Release-iphoneos/ZhiXing.app" "$app"
plist="$app/Info.plist"
executable=$(plutil -extract CFBundleExecutable raw "$plist")
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == app.zhixing.mobile ]]
[[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "$version" ]]
[[ $(plutil -extract CFBundleSupportedPlatforms.0 raw "$plist") == iPhoneOS ]]
lipo "$app/$executable" -verify_arch arm64

# Never ship a device provisioning profile or code signature. The linker may
# have added an ad-hoc signature even though Xcode signing was disabled.
if [[ -n $(find "$app" \( -name '*.mobileprovision' -o -name '_CodeSignature' -o -name 'CodeResources' \) -print) ]]; then
    printf 'Unexpected provisioning or signature resources in the app bundle.\n' >&2
    exit 1
fi
otool -l "$app/$executable" > "$staging/load-commands.txt"
if grep -q 'cmd LC_CODE_SIGNATURE' "$staging/load-commands.txt"; then
    codesign --remove-signature "$app/$executable"
    otool -l "$app/$executable" > "$staging/load-commands.txt"
    if grep -q 'cmd LC_CODE_SIGNATURE' "$staging/load-commands.txt"; then
        printf 'The executable is still signed.\n' >&2
        exit 1
    fi
fi

ipa="ZhiXing-iOS-${version}-unsigned.ipa"
(
    cd "$staging"
    ditto -c -k --norsrc --keepParent Payload "$ipa"
    unzip -tq "$ipa"
    shasum -a 256 "$ipa" > "${ipa}.sha256"
)
mv "$staging/$ipa" "$staging/${ipa}.sha256" "$output/"
printf 'Packaged %s\n' "$output/$ipa"
