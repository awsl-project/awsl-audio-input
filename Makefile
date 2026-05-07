APP_NAME := AwslVoiceInput
DIST := dist/$(APP_NAME).app
INSTALL_DIR := /Applications

.PHONY: build run install clean

build:
	./Scripts/build-app.sh

run: build
	open $(DIST)

install: build
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	cp -R "$(DIST)" "$(INSTALL_DIR)/"
	@echo "已安装到 $(INSTALL_DIR)/$(APP_NAME).app"

clean:
	rm -rf .build dist
