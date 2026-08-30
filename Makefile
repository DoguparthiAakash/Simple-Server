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
