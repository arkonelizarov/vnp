#!/bin/bash
# Builds VNP with Xcode. Needs Go, XcodeGen and Config/Local.xcconfig with your developer team.
# Usage: build.sh [--install] [--unsigned] | build.sh --test | build.sh --release [BUILD_SETTING=VALUE ...]
# --release signs with Developer ID, has Apple notarize the app and writes build/VNP.dmg to download and build/VNP.zip for updates.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
mkdir -p build/engine build/VNP.iconset build/tools

if [[ ${1:-} == --release && -n $(git status --porcelain) ]]; then
	echo "Commit your changes first: a release is built from a commit." >&2
	exit 1
fi

# The disk image is made last, and its name must be free.
if [[ ${1:-} == --release && -e /Volumes/VNP ]]; then
	echo "Eject the disk VNP first." >&2
	exit 1
fi

# The tests need neither the engine nor the icon.
if [[ ${1:-} == --test ]]; then
	xcodegen generate --quiet
	exec xcodebuild test -quiet -project VNP.xcodeproj -scheme Tests -destination "platform=macOS,arch=arm64" -derivedDataPath build/xcode.noindex
fi

# macOS remembers every copy of an app that it sees, and could then open one of these instead of the one in Applications.
forget_copies() {
	find build/xcode.noindex build/release.noindex -name VNP.app -type d -prune -print0 2>/dev/null | while IFS= read -r -d '' copy; do
		/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$root/$copy" >/dev/null 2>&1 || true
	done || true
}
# Bash 3.2 would report success after an unset variable, so the script says itself that it got to its end.
finished=
trap 'code=$?; forget_copies; [[ $code != 0 || -n $finished ]] || code=1; exit $code' EXIT

# WireGuard's Go engine, built with the upstream Makefile (it patches a private copy of Go so that
# timers keep running while the Mac sleeps). Rebuilt when its sources or Go itself change, and for
# every release, so that a release comes from its commit alone.
engine=$(go version; cat Vendor/WireGuard/WireGuardKitGo/*)
if [[ ${1:-} == --release || ! -f build/engine/libwg-go.a || "$engine" != "$(cat build/engine/inputs 2>/dev/null)" ]]; then
	rm -rf build/engine build/engine-tmp
	mkdir -p build/engine
	make -C Vendor/WireGuard/WireGuardKitGo ARCHS=arm64 DEPLOYMENT_TARGET_CLANG_FLAG_NAME=mmacosx-version-min \
		DEPLOYMENT_TARGET_CLANG_ENV_NAME=MACOSX_DEPLOYMENT_TARGET MACOSX_DEPLOYMENT_TARGET=14.0 \
		CONFIGURATION_BUILD_DIR="$root/build/engine" CONFIGURATION_TEMP_DIR="$root/build/engine-tmp"
	printf '%s\n' "$engine" > build/engine/inputs
fi

swiftc -swift-version 6 -parse-as-library -o build/tools/icon Sources/VNP/Logo.swift scripts/icon.swift
build/tools/icon build/VNP.iconset
iconutil -c icns build/VNP.iconset -o build/VNP.icns
xcodegen generate --quiet

if [[ ${1:-} == --release ]]; then
	# Without these a public build could never update itself.
	settings=$(xcodebuild -showBuildSettings -project VNP.xcodeproj -target VNP -configuration Release "${@:2}")
	for name in DEVELOPMENT_TEAM VNP_UPDATE_REPOSITORY; do
		value=$(sed -n "s/^ *$name = //p" <<<"$settings" | head -1)
		if [[ -z $value ]]; then
			echo "Set $name in Config/Local.xcconfig first." >&2
			exit 1
		fi
	done
	archive=build/release.noindex/VNP.xcarchive
	rm -rf build/release.noindex build/VNP.zip build/VNP.dmg
	mkdir -p build/release.noindex
	xcodebuild archive -quiet -project VNP.xcodeproj -scheme VNP -configuration Release \
		-destination "generic/platform=macOS" -derivedDataPath build/xcode.noindex -archivePath "$archive" \
		-allowProvisioningUpdates "${@:2}"
	xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist Config/Export/ExportOptions.plist \
		-exportPath build/release.noindex/upload -allowProvisioningUpdates
	echo "Uploaded. Waiting for Apple's check…"
	for _ in $(seq 1 60); do
		if xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath build/release.noindex/app >/dev/null 2>&1; then
			# Without its symbols a crash report of this build cannot be read. They lie outside build/, which may be deleted at any time.
			app=build/release.noindex/app/VNP.app
			uuids() { xcrun dwarfdump --uuid "$@" | awk '{ print $2 }'; }
			for program in "$app"/Contents/MacOS/* "$app"/Contents/Library/SystemExtensions/*/Contents/MacOS/*; do
				id=$(uuids "$program")
				if [[ -z $id || $(uuids "$archive"/dSYMs/*.dSYM) != *"$id"* ]]; then
					echo "The debug symbols do not belong to $program." >&2
					exit 1
				fi
			done
			info=$app/Contents/Info.plist
			symbols=symbols/$(plutil -extract CFBundleShortVersionString raw "$info")-$(plutil -extract CFBundleVersion raw "$info")-$(git rev-parse --short HEAD)
			mkdir -p "$symbols"
			ditto "$archive/dSYMs" "$symbols"
			# Without --norsrc the archive would hold "._" files, and the signature would break after a plain unzip.
			ditto -c -k --norsrc --keepParent build/release.noindex/app/VNP.app build/VNP.zip
			unzip -q build/VNP.zip -d build/release.noindex/unzipped
			codesign --verify --deep --strict build/release.noindex/unzipped/VNP.app
			scripts/dmg/dmg.sh build/release.noindex/app/VNP.app build/VNP.dmg
			echo "Ready: build/VNP.zip and build/VNP.dmg. The app in both is signed and notarized; the image itself is not signed,"
			echo "because that needs a Developer ID certificate on this Mac."
			echo "Debug symbols: $symbols. Keep them."
			finished=1
			exit 0
		fi
		sleep 20
	done
	echo "Apple has not approved the app yet. See Xcode → Window → Organizer." >&2
	exit 1
fi

signing=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration)
[[ " $* " != *" --unsigned "* ]] || signing=(CODE_SIGNING_ALLOWED=NO)
xcodebuild build -quiet -project VNP.xcodeproj -scheme VNP -configuration Release \
	-destination "platform=macOS,arch=arm64" -derivedDataPath build/xcode.noindex "${signing[@]}"
app=build/xcode.noindex/Build/Products/Release/VNP.app
echo "Built: $app"

if [[ " $* " == *" --install "* ]]; then
	ditto "$app" /Applications/VNP.app
	echo "Installed: /Applications/VNP.app"
fi
finished=1
