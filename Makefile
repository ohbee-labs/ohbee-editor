BINARY        = OhbeeEditor
APP           = Ohbee\ Editor.app
BUNDLE        = $(APP)/Contents
VERSION       = 1.1.11
LSREGISTER    = /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
LOGO          = Sources/OhbeeEditor/Resources/logo.png
ICONSET       = .build/AppIcon.iconset
NOTARY_ZIP    = .build/OhbeeEditor-notarize.zip
DEVELOPER_ID ?= Developer ID Application: Your Name (XXXXXXXXXX)

.PHONY: check-toolchain build test selftest bundle run dev install install-dev clean icon codesign notarize check-version

check-toolchain:
	@developer_dir=$$(xcode-select -p 2>/dev/null || true); \
	if [ -z "$$developer_dir" ]; then \
	  echo "No active Apple developer directory. Install Xcode and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"; \
	  exit 1; \
	fi; \
	case "$$developer_dir" in \
	  */CommandLineTools) \
	    echo "Ohbee Editor's SwiftUI app target requires the full Xcode toolchain; Command Line Tools alone may be missing SwiftUIMacros."; \
	    echo "Select Xcode with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"; \
	    exit 1 ;; \
	esac; \
	echo "Using Xcode developer directory: $$developer_dir"

build: check-toolchain
	swift build -c release

test:
	swift run OhbeeEditorSelfTests

selftest:
	swift run OhbeeEditorSelfTests

bundle: build
	rm -rf $(APP)
	mkdir -p $(BUNDLE)/MacOS $(BUNDLE)/Resources
	cp .build/release/$(BINARY) $(BUNDLE)/MacOS/$(BINARY)
	cp Support/Info.plist $(BUNDLE)/Info.plist
	cp Sources/OhbeeEditor/Resources/logo.png $(BUNDLE)/Resources/
	cp Support/AppIcon.icns $(BUNDLE)/Resources/AppIcon.icns
	@if [ -d .build/release/OhbeeEditor_OhbeeEditor.bundle ]; then \
	  cp -R .build/release/OhbeeEditor_OhbeeEditor.bundle $(BUNDLE)/Resources/; \
	fi
	@echo "Bundle created: $(APP)"

# Open the release bundle for quick testing (registers file types at dev path — use 'make dev' during development)
run: bundle
	open $(APP)

# Run during development — uses swift run, no app bundle, no file type registration
dev:
	swift run

# Install the signed, sandboxed artifact. DEVELOPER_ID must name a valid signing identity.
install: codesign
	cp -R $(APP) /Applications/
	$(LSREGISTER) -f "/Applications/Ohbee Editor.app"
	@echo "Installed signed sandboxed app to /Applications/Ohbee Editor.app"

# Explicit local-development install. This artifact is unsigned and therefore not sandboxed.
install-dev: bundle
	cp -R $(APP) /Applications/
	$(LSREGISTER) -f "/Applications/Ohbee Editor.app"
	@echo "Installed unsigned development app (App Sandbox is not active)."

# Works in .build and not in /tmp, where another user of the same Mac could prepare the folder.
icon:
	@sips -g pixelWidth $(LOGO) | grep -q "pixelWidth: [0-9]" || { echo "Cannot read $(LOGO)"; exit 1; }
	mkdir -p $(ICONSET)
	@set -e; for size in 16 32 128 256 512; do \
	  double=$$((size * 2)); \
	  sips -z $$size $$size $(LOGO) --out $(ICONSET)/icon_$${size}x$${size}.png >/dev/null; \
	  sips -z $$double $$double $(LOGO) --out $(ICONSET)/icon_$${size}x$${size}@2x.png >/dev/null; \
	done
	iconutil -c icns $(ICONSET) -o Support/AppIcon.icns
	@echo "Generated Support/AppIcon.icns. Commit it, because the bundle uses it."

# Sign with hardened runtime (required for notarization).
# Set DEVELOPER_ID before calling: make codesign DEVELOPER_ID="Developer ID Application: You (TEAMID)"
# The app has no nested code. --deep would only hide code that got in by mistake.
codesign: bundle
	codesign --force --options runtime \
	  --entitlements Support/Entitlements.plist \
	  --sign "$(DEVELOPER_ID)" \
	  $(APP)
	@echo "Signed: $(APP)"
	codesign --verify --strict $(APP)

# Submit for Apple notarization then staple the ticket. The tool accepts a zip, not an app folder.
# Requires 'notarytool-profile' stored in Keychain (xcrun notarytool store-credentials).
notarize: codesign
	ditto -c -k --keepParent $(APP) $(NOTARY_ZIP)
	xcrun notarytool submit $(NOTARY_ZIP) \
	  --keychain-profile "notarytool-profile" \
	  --wait
	xcrun stapler staple $(APP)
	@echo "Notarized and stapled: $(APP)"

# Version numbers live in three files. Catch drift before tagging a release.
check-version:
	@plist_version=$$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist); \
	readme_version=$$(grep -m1 '^Current release:' README.md | sed -E 's/.*\*\*([^*]+)\*\*.*/\1/'); \
	echo "Makefile:   $(VERSION)"; \
	echo "Info.plist: $$plist_version"; \
	echo "README.md:  $$readme_version"; \
	if [ "$(VERSION)" != "$$plist_version" ] || [ "$(VERSION)" != "$$readme_version" ]; then \
	  echo "Version mismatch. Update Makefile, Support/Info.plist, and README.md together."; \
	  exit 1; \
	fi; \
	echo "Versions agree."

clean:
	$(LSREGISTER) -u $(APP) 2>/dev/null || true
	rm -rf .build $(APP)
