.PHONY: build run clean

BINARY=server

build:
	CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o $(BINARY) ./cmd/server

run:
	PORT=9090 ./$(BINARY)

clean:
	rm -f $(BINARY)
	rm -f simple-server.db
