# CodaAIStems.dylib — AI 本地伴奏双轨注入插件
# Build parameters follow the lanrenwanji/coda-plugins Makefile paradigm:
# arm64, iOS 16.2 deployment target, install_name @rpath/<name>.dylib.

SDK ?= $(shell xcrun --sdk iphoneos --show-sdk-path)
TARGET := arm64-apple-ios16.2
BUILD := build

CFLAGS := -target $(TARGET) -isysroot $(SDK) -fobjc-arc -O2 -Wall
SWIFTFLAGS := -target $(TARGET) -sdk $(SDK) -O -swift-version 5

SWIFT_SOURCES := \
	Sources/PluginPrefs.swift \
	Sources/HostBridge.swift \
	Sources/StreamCapture.swift \
	Sources/OnlineSeparation.swift \
	Sources/StemModelManager.swift \
	Sources/LocalStemSeparationEngine.swift \
	Sources/StemMixerPlayer.swift \
	Sources/AccompanimentCoordinator.swift \
	Sources/PluginEntry.swift \
	Sources/PluginSettingsView.swift \
	Sources/ModelManagerView.swift \
	Sources/DualTrackView.swift

.PHONY: all clean
all: $(BUILD)/CodaAIStems.dylib

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/Bootstrap.o: Sources/Bootstrap.m | $(BUILD)
	clang $(CFLAGS) -c -o $@ $<

$(BUILD)/CodaAIStems.dylib: $(SWIFT_SOURCES) $(BUILD)/Bootstrap.o | $(BUILD)
	swiftc $(SWIFTFLAGS) -module-name CodaAIStems -parse-as-library -emit-library -o $@ \
		$(SWIFT_SOURCES) \
		$(BUILD)/Bootstrap.o \
		-framework UIKit -framework SwiftUI -framework AVFoundation \
		-framework MediaPlayer -framework CoreML -framework Accelerate \
		-framework UniformTypeIdentifiers -framework Security \
		-Xlinker -install_name -Xlinker @rpath/CodaAIStems.dylib
	@echo "Built $@"
	@file $@ || true
	@ls -lh $@

clean:
	rm -rf $(BUILD)
