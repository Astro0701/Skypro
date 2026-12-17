CC       := /usr/bin/clang
ARCH     := -arch arm64 -mmacosx-version-min=13.0
TEST_BIN := test_hid_protocols

.PHONY: all build test e2e clean

all: build

build:
	./build.sh

test: build
	$(CC) $(ARCH) -O2 -Wall -Wextra -Isrc/common -framework CoreGraphics \
		-o $(TEST_BIN) tests/test_hid_protocols.c
	./$(TEST_BIN) ./SkyproHIDBridge

e2e:
	python3 tests/run_e2e_suite.py

clean:
	rm -rf .build Skypro.app SkyPro.app SkyDriver.app SkyproHIDBridge SkyProHIDBridge SkyDriverHIDBridge $(TEST_BIN)
