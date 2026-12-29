# Simple-Server orchestrator — pure C build (replaces the Go binary).
#
# Downloads the Mongoose amalgamated source (2 files, MIT licensed) into
# ../ui-c on first build if it is not there yet, so no Go toolchain and no
# vendored source are needed. For the Pi Zero 2 W cross build:
#   make CC=arm-linux-gnueabihf-gcc
MG_VERSION ?= 7.14
SS_VERSION ?= 1.2.0
CC        ?= cc
CFLAGS    ?= -std=gnu11 -O2 -Wall -Wextra -Wno-unused-parameter -fno-asynchronous-unwind-tables
MG_DIR    := ../ui-c
MG_SRC    := $(MG_DIR)/mongoose.c $(MG_DIR)/mongoose.h
MONGOOSE_URL := https://raw.githubusercontent.com/cesanta/mongoose/$(MG_VERSION)/mongoose

.DEFAULT_GOAL := orchestrator

$(MG_SRC):
	@echo "downloading Mongoose $(MG_VERSION) amalgamated source..."
	wget -q $(MONGOOSE_URL).c -O $(MG_DIR)/mongoose.c
	wget -q $(MONGOOSE_URL).h -O $(MG_DIR)/mongoose.h

orchestrator: orchestrator.c $(MG_SRC)
	$(CC) $(CFLAGS) -I$(MG_DIR) -DSS_VERSION=\"$(SS_VERSION)\" -o $@ orchestrator.c $(MG_DIR)/mongoose.c

install: orchestrator
	install -Dm755 orchestrator /opt/simple-server/bin/orchestrator

uninstall:
	rm -f /opt/simple-server/bin/orchestrator

clean:
	rm -f orchestrator

.PHONY: clean install uninstall
