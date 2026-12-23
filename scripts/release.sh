#!/bin/bash
set -euo pipefail

VERSION="${1:?Usage: scripts/release.sh <version>  (e.g. 1.4.0)}"
TAG="v${VERSION}"
DMG="turkeng-${VERSION}.dmg"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: working tree must be clean before running release.sh." >&2
  exit 1
fi

if git rev-parse "${TAG}" >/dev/null 2>&1; then
  echo "Error: local tag ${TAG} already exists." >&2
  exit 1
fi

REMOTE_TAG="$(git ls-remote --tags origin "refs/tags/${TAG}")"
if [[ -n "${REMOTE_TAG}" ]]; then
  echo "Error: remote tag ${TAG} already exists on origin." >&2
  exit 1
fi

echo "==> Updating version in Project.swift"
sed -i '' "s/\"MARKETING_VERSION\": \".*\"/\"MARKETING_VERSION\": \"${VERSION}\"/" Project.swift

echo "==> Installing dependencies and generating workspace"
tuist install
tuist generate --no-open

echo "==> Building Release turkeng ${TAG}"
xcodebuild -workspace turkeng.xcworkspace -scheme turkeng \
  -configuration Release -derivedDataPath build \
  MACOSX_DEPLOYMENT_TARGET=15.0 \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  DEVELOPMENT_TEAM="3N28465E96" \
  CODE_SIGN_STYLE="Manual" \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  MARKETING_VERSION="${VERSION}" \
  clean build

echo "==> Notarizing app"
ditto -c -k --keepParent build/Build/Products/Release/turkeng.app /tmp/turkeng-notarize.zip
xcrun notarytool submit /tmp/turkeng-notarize.zip --keychain-profile "notary" --wait
xcrun stapler staple build/Build/Products/Release/turkeng.app

echo "==> Creating DMG"
rm -rf /tmp/turkeng-dmg
mkdir /tmp/turkeng-dmg
cp -R build/Build/Products/Release/turkeng.app /tmp/turkeng-dmg/
ln -s /Applications /tmp/turkeng-dmg/Applications
hdiutil create -volname turkeng -srcfolder /tmp/turkeng-dmg -ov -format UDZO "${DMG}"

echo "==> Notarizing DMG"
xcrun notarytool submit "${DMG}" --keychain-profile "notary" --wait
xcrun stapler staple "${DMG}"

echo "==> Committing version bump, tagging ${TAG}, and pushing atomically"
if [[ -n "$(git status --porcelain Project.swift)" ]]; then
  git add Project.swift
  git commit -m "Bump version to ${VERSION}"
fi
git tag -a "${TAG}" -m "turkeng ${TAG}"
git push --atomic origin HEAD "${TAG}"

echo "==> Publishing GitHub release ${TAG}"
gh release create "${TAG}" "${DMG}" \
  --verify-tag \
  --title "turkeng ${TAG}" \
  --generate-notes

echo "==> Cleaning up"
rm -rf build /tmp/turkeng-dmg /tmp/turkeng-notarize.zip "${DMG}"

echo "==> Done! https://github.com/bilalbayram/turkeng/releases/tag/${TAG}"
