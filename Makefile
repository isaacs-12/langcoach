# Lang Coach — developer commands
#
# The Xcode project lives in the nested LangCoach/ directory.
# Builds are unsigned (CODE_SIGN_IDENTITY="-") to match the allowed dev workflow.

PROJECT      := LangCoach/LangCoach.xcodeproj
SCHEME       := LangCoach
APP          := LangCoach.app
DERIVED      := build
UNSIGNED     := CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

# Use a local DerivedData dir so the built app is easy to find.
XCB          := xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
                  -derivedDataPath $(DERIVED) -destination 'platform=macOS'

DEBUG_APP    := $(DERIVED)/Build/Products/Debug/$(APP)

# Signed development builds (iCloud sync against CloudKit's Development
# environment). The team ID is read from your Developer ID certificate so it
# never has to be committed to the project file.
TEAM_ID      ?= $(shell security find-identity -v -p codesigning 2>/dev/null | sed -nE 's/.*Developer ID Application: .*\(([A-Z0-9]{10})\).*/\1/p' | head -1)
SIGNED_DIR   := $(DERIVED)/signed
SIGNED_APP   := $(SIGNED_DIR)/Build/Products/Debug/$(APP)
RELEASE_APP  := $(DERIVED)/Build/Products/Release/$(APP)

.DEFAULT_GOAL := help

.PHONY: help build build-ios test test-server run start restart release release-unsigned open-release build-signed run-signed testflight install-mac cloudkit-schema stop clean reset



help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	  | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

build: ## Build Debug (unsigned)
	$(XCB) -configuration Debug build $(UNSIGNED)

build-ios: ## Build for the iOS Simulator (unsigned) — a compile check for the iPhone app
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED) \
	  -destination 'generic/platform=iOS Simulator' -configuration Debug build $(UNSIGNED)

test: ## Run the core unit tests (pure Swift; no Xcode project needed)
	swift test

test-server: ## Lint, type-check and test the AI proxy in server/
	cd server && uv sync --extra gcp && uv run ruff check && uv run mypy && uv run pytest

run: build ## Build then launch the app
	open $(DEBUG_APP)

start: run ## Alias for `run`

restart: stop run ## Quit the running app, rebuild, relaunch

# Cut a real release: signed + notarized build, git tag, GitHub release.
# `make release` bumps the last version component (0.0.1 -> 0.0.2);
# `make release VERSION=1.0.0` releases an explicit version instead.
# One-time setup (Developer ID cert, notary profile, gh auth) is documented
# at the top of scripts/release.sh.
release: ## Sign, notarize, tag & publish a release (VERSION=x.y.z optional)
	VERSION="$(VERSION)" ./scripts/release.sh

build-signed: ## Build Debug signed with your team (iCloud Development environment)
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(SIGNED_DIR) \
	  -destination 'platform=macOS' -configuration Debug -allowProvisioningUpdates \
	  DEVELOPMENT_TEAM=$(TEAM_ID) CODE_SIGN_STYLE=Automatic build

run-signed: build-signed stop ## Build signed Debug, then launch it
	open $(SIGNED_APP)

cloudkit-schema: build-signed stop ## Create every record type in CloudKit Development (then deploy it in the CloudKit Console)
	./scripts/cloudkit-schema.sh "$(SIGNED_APP)"

install-mac: ## Build the Mac app signed for iCloud Production and install it in /Applications
	./scripts/install-mac.sh

testflight: ## Archive the iOS app and upload it to TestFlight (DRY_RUN=1 to skip the upload)
	DRY_RUN="$(DRY_RUN)" ./scripts/testflight.sh

release-unsigned: ## Build Release (unsigned, local only) -> $(RELEASE_APP)
	$(XCB) -configuration Release build $(UNSIGNED)
	@echo "Release app: $(RELEASE_APP)"

open-release: release-unsigned ## Build unsigned Release then launch it
	open $(RELEASE_APP)

stop: ## Quit the running app
	@osascript -e 'quit app "$(SCHEME)"' 2>/dev/null || true

clean: ## Clean Xcode build artifacts
	$(XCB) clean

reset: ## Remove the local DerivedData dir
	rm -rf $(DERIVED)
