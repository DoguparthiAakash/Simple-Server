# Simple-Server ultra-light web UI (C + Mongoose)
#
# Fetches the Mongoose amalgamated source (2 files, MIT licensed) on first
# build, then compiles a single tiny static binary. Ideal for the Raspberry
# Pi Zero 2 W: RSS is typically well under 2 MB.
#
# Usage:
#   make            # build ./webui
#   make run        # build and start on http://0.0.0.0:8080
#   make run LISTEN=http://0.0.0.0:9000
# Cross-compile for Pi Zero 2 W (32-bit armv7):
#   make CC=arm-linux-gnueabihf-gcc
# Cross-compile for Pi OS 64-bit (aarch64):
#   make CC=aarch64-linux-gnu-gcc

MG_VERSION ?= 7.14
SS_VERSION ?= 1.2.0
CC        ?= cc
CFLAGS    ?= -Os -Wall -Wextra -std=gnu11 -DMG_ENABLE_LINES=0 -DSS_VERSION="$(SS_VERSION)"
LDFLAGS   ?= -s

MONGOOSE_URL := https://raw.githubusercontent.com/cesanta/mongoose/$(MG_VERSION)/mongoose

.PHONY: all run clean

all: webui

mongoose.c mongoose.h:
	@echo "downloading Mongoose $(MG_VERSION) amalgamated source..."
	wget -q $(MONGOOSE_URL).c -O mongoose.c
	wget -q $(MONGOOSE_URL).h -O mongoose.h

webui: webui.c mongoose.c mongoose.h
	$(CC) $(CFLAGS) webui.c mongoose.c -o webui $(LDFLAGS)

run: webui
	./webui -l $(LISTEN) -d ../modstore -w ./www

clean:
	rm -f webui mongoose.c mongoose.h
