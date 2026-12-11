# Tests build into their own folder: Xcode's compiler and the Command Line Tools' one cannot
# share build products. Tests need XCTest, which ships with Xcode, not the Command Line Tools. If xcode-select points at
# the Command Line Tools, this uses the Xcode in /Applications for the test run only.
XCODE_DEV := /Applications/Xcode.app/Contents/Developer

.PHONY: build test app run demo clean install release

build:
	swift build

test:
	DEVELOPER_DIR=$(XCODE_DEV) swift test --build-path .build-test

app:
	./scripts/bundle.sh

run: app
	open build/Keystat.app

# Simulated typing in a throwaway database, rendered to PNGs. Never touches real data.
demo: build
	rm -rf build/demo && mkdir -p build/demo
	.build/debug/keystat-dev simulate build/demo/demo.sqlite 24
	.build/debug/keystat-dev render build/demo/demo.sqlite build/demo/screens
	KEYSTAT_DB=build/demo/demo.sqlite .build/debug/keystat week

# Build, copy to /Applications and run setup: the whole install in one command.
install:
	./scripts/install.sh

# A zip of the app plus its checksum, as a release publishes them (build/release).
# Built apart from build/Keystat.app and ad-hoc signed: a signature made with this Mac's own
# local identity would not verify on anyone else's.
release:
	KEYSTAT_APP_DIR=build/release KEYSTAT_SIGN_IDENTITY=- ./scripts/bundle.sh
	cd build/release && rm -f Keystat.zip && ditto -c -k --keepParent Keystat.app Keystat.zip && shasum -a 256 Keystat.zip | tee Keystat.zip.sha256

clean:
	rm -rf .build .build-test build
