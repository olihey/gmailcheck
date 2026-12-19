APP_NAME := GmailCheck
APP_BUNDLE := build/$(APP_NAME).app
BINARY_RELEASE := .build/release/$(APP_NAME)

.PHONY: all build app run test clean install

all: app

build:
	swift build -c release -Xswiftc -Osize

app: build
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	@cp "$(BINARY_RELEASE)" "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	@strip -x "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	@cp Resources/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	@cp Resources/AppIcon.icns "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"
	@codesign --force --deep --sign - "$(APP_BUNDLE)"
	@touch "$(APP_BUNDLE)"
	@echo "Built $(APP_BUNDLE) ($$(du -sh "$(APP_BUNDLE)" | cut -f1))"

run: app
	open "$(APP_BUNDLE)"

install: app
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(APP_BUNDLE)" "/Applications/$(APP_NAME).app"
	@echo "Installed /Applications/$(APP_NAME).app"

test:
	swift test

clean:
	rm -rf .build build
