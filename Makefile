APP = build/DuplicatePhotoFinder.app
BIN = $(APP)/Contents/MacOS/DuplicatePhotoFinder
SWIFT = swiftc -swift-version 5 -target arm64-apple-macos15.0 -module-cache-path build/modules -O
CORE = Sources/Library.swift Sources/TileRows.swift Sources/Core.swift Sources/Store.swift Sources/Scanner.swift

all: $(BIN)

$(BIN): Sources/*.swift Info.plist AppIcon.icns Makefile
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp AppIcon.icns $(APP)/Contents/Resources/
	cp Info.plist $(APP)/Contents/
	$(SWIFT) Sources/*.swift -o $@
	xattr -d com.apple.FinderInfo $(APP) 2>/dev/null || true
	codesign --force --sign - $(APP)

test: build/tests
	build/tests

build/tests: $(CORE) Tests/*.swift Makefile
	mkdir -p build
	$(SWIFT) $(CORE) Tests/*.swift -o $@

vision: build/tests
	build/tests --vision

library: build/tests
	build/tests --library
