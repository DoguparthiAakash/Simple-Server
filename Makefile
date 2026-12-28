.PHONY: build build-x86 build-arm64 build-riscv run dev lint test clean

BINARY=server

build:
	CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o $(BINARY) ./cmd/server

build-x86:
	GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o $(BINARY)_x86_64 ./cmd/server

build-arm64:
	GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o $(BINARY)_arm64 ./cmd/server

build-riscv:
	GOOS=linux GOARCH=riscv64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o $(BINARY)_riscv64 ./cmd/server

dev:
	go run ./cmd/server

lint:
	go vet ./...

test:
	go test -v ./...

run:
	PORT=9090 ./$(BINARY)

clean:
	rm -f $(BINARY) $(BINARY)_x86_64 $(BINARY)_arm64 $(BINARY)_riscv64
	rm -f simple-server.db
	cd cmd/sys-daemon && cargo clean

build-daemon:
	cd cmd/sys-daemon && cargo build --release

install: build build-daemon
	mkdir -p /opt/simple-server/bin
	mkdir -p /opt/simple-server/web
	cp $(BINARY) /opt/simple-server/bin/
	cp cmd/sys-daemon/target/release/sys-daemon /opt/simple-server/bin/
	cp -r web/* /opt/simple-server/web/
	cp deploy/simple-server.service /etc/systemd/system/
	cp deploy/sys-daemon.service /etc/systemd/system/
	systemctl daemon-reload

# ---------------------------------------------------------------------------
# Pure C stack (Pi Zero 2 W native, no Go/Rust toolchain needed)
#   make c           build orchestrator + webui C binaries
#   make c-install   install C binaries + module store into /opt/simple-server
#   make c-uninstall remove them again
#   make c-test      run the API integration test suite (tests/api-test.sh)
SS_VERSION ?= 1.1.0
C_CC      ?= cc

c: c-orchestrator c-webui

c-orchestrator:
	$(MAKE) -C orchestrator SS_VERSION=$(SS_VERSION)

c-webui:
	$(MAKE) -C ui-c SS_VERSION=$(SS_VERSION)

c-install: c
	install -Dm755 orchestrator/orchestrator /opt/simple-server/bin/orchestrator
	install -Dm755 ui-c/webui /opt/simple-server/bin/webui
	mkdir -p /opt/simple-server/ui-c-www /etc/simple-server
	cp -r ui-c/www/. /opt/simple-server/ui-c-www/
	if [ -d modstore ]; then mkdir -p /etc/simple-server/modules; \
		cp modstore/catalog.json /etc/simple-server/; \
		for m in modstore/modules/*/; do \
			n=$$(basename $$m); \
			for s in install.sh remove.sh status.sh; do \
				[ -f $$m$$s ] && install -Dm755 $$m$$s /etc/simple-server/modules/$$n/$$s || true; \
			done; \
		done; fi
	@echo "installed Simple-Server $(SS_VERSION) to /opt/simple-server"

c-uninstall:
	rm -rf /opt/simple-server
	@echo "removed /opt/simple-server (module data in /etc/simple-server kept)"

c-test:
	bash tests/api-test.sh

.PHONY: c c-orchestrator c-webui c-install c-uninstall c-test
