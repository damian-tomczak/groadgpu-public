CXX ?= c++
CXXFLAGS ?= -O2 -g
CPPFLAGS += -I../include
WARNINGS := -std=c++17 -Wall -Wextra -Wpedantic -Wconversion -Wshadow
BUILD_DIR ?= ../build/taau-reference

.PHONY: all test sanitize clean
all: $(BUILD_DIR)/taau_reference

$(BUILD_DIR):
	mkdir -p $@

$(BUILD_DIR)/taau_reference: main.cpp taau_reference.cpp taau_reference.h ../include/taau_frame.h ../include/taau_geometry.h | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(WARNINGS) main.cpp taau_reference.cpp -o $@

$(BUILD_DIR)/test_taau: test_taau.cpp taau_reference.cpp taau_reference.h ../include/taau_frame.h ../include/taau_geometry.h | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(WARNINGS) test_taau.cpp taau_reference.cpp -o $@

test: $(BUILD_DIR)/test_taau $(BUILD_DIR)/taau_reference
	$(BUILD_DIR)/test_taau
	python3 test_cli.py $(BUILD_DIR)/taau_reference

sanitize:
	$(MAKE) BUILD_DIR=../build/taau-reference-sanitize CXXFLAGS="-O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer" test

clean:
	rm -f $(BUILD_DIR)/taau_reference $(BUILD_DIR)/test_taau
