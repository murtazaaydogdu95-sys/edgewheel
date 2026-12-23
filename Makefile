# Build output lives outside ~/Documents: iCloud Drive syncs this folder and
# adds file-provider attributes that break code signing (and would upload
# every build to iCloud).
# The app's name, from the one place it is set.
APP_NAME      := $(shell awk '/^ *APP_NAME:/ { print $$2; exit }' Converter/project.yml)
DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
BUILD_ROOT    ?= $(HOME)/Library/Caches/$(APP_NAME)
CORE          := Packages/ConverterCore
CORE_BUILD    := $(BUILD_ROOT)/ConverterCore
SWIFT         := DEVELOPER_DIR=$(DEVELOPER_DIR) swift

.PHONY: core core-test edge-test cli project app app-test run test readme-images clean

core:
	$(SWIFT) build --package-path $(CORE) --scratch-path $(CORE_BUILD)

core-test: core
	$(SWIFT) test --package-path $(CORE) --scratch-path $(CORE_BUILD)

edge-test:
	$(SWIFT) test --package-path Packages/EdgeInput --scratch-path $(BUILD_ROOT)/EdgeInput

# Prints the path of the built CLI, e.g. `$(make -s cli) list photo.heic`.
cli:
	@$(SWIFT) build --package-path $(CORE) --scratch-path $(CORE_BUILD) >&2
	@echo $$($(SWIFT) build --package-path $(CORE) --scratch-path $(CORE_BUILD) --show-bin-path)/edgewheel

# --- App ------------------------------------------------------------------
APP_BUILD     := $(BUILD_ROOT)/DerivedData
APP           := $(APP_BUILD)/Build/Products/Debug/$(APP_NAME).app
# Drops Xcode log noise unrelated to this project.
NOISE         := iOSSimulator|appintentsmetadataprocessor|com\.apple\.linkd
XCODEBUILD    := DEVELOPER_DIR=$(DEVELOPER_DIR) xcodebuild -project Converter/Converter.xcodeproj \
                 -scheme Converter -configuration Debug -derivedDataPath $(APP_BUILD)

project:
	cd Converter && xcodegen generate --quiet

app: project
	@set -o pipefail; $(XCODEBUILD) build 2>&1 | grep -vE "$(NOISE)" | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)"

app-test: project
	@set -o pipefail; $(XCODEBUILD) test 2>&1 | grep -vE "$(NOISE)" | grep -E "error:|warning:|Test Case.*failed|Executed|TEST (SUCCEEDED|FAILED)"

# Quits a running copy, then launches the fresh build.
run: app
	-pkill -x $(APP_NAME); sleep 0.5
	open "$(APP)"

test: core-test edge-test app-test

# Renders the README's pictures from the app's own views into docs/images.
README_IMAGES := $(CURDIR)/docs/images
readme-images: project
	@set -o pipefail; TEST_RUNNER_README_IMAGES=$(README_IMAGES) $(XCODEBUILD) test \
		-only-testing:ConverterTests/ReadmeImageTests 2>&1 | grep -vE "$(NOISE)" \
		| grep -E "error:|Test Case.*(passed|failed)|TEST (SUCCEEDED|FAILED)"
	mkdir -p $(README_IMAGES)
	sips -s format png --resampleWidth 256 "$(APP)/Contents/Resources/AppIcon.icns" \
		--out $(README_IMAGES)/icon.png >/dev/null
	sips -s format png --resampleWidth 1024 "$(APP)/Contents/Resources/AppIcon.icns" \
		--out $(README_IMAGES)/icon-1024.png >/dev/null

clean:
	rm -rf $(BUILD_ROOT)
