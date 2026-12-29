APP := $(notdir $(CURDIR))

.PHONY: dev demo test lint build clean

dev demo:
	@go run .

test:
	go test -v -cover ./...

lint:
	go vet ./...

build:
	go build -o bin/$(APP) .

clean:
	rm -f bin/$(APP)
