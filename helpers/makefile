# Enhanced Makefile for C-based performance widgets and icon management

CC = clang
CXX = clang++
CFLAGS = -O2 -Wall -Wextra -framework CoreFoundation -framework IOKit
PERF_CLOCK_CFLAGS = -O2 -std=c99 -Wall -Wextra
SYSTEM_INFO_LIBS = -framework SystemConfiguration
CXXFLAGS = -O2 -std=c++17 -Wall -Wextra
INSTALL_DIR = $(HOME)/.config/sketchybar/bin

# Original targets
ORIGINAL_TARGETS = clock_widget system_info_widget system_info_popup_helper perf_clock space_manager submenu_hover \
                   popup_anchor popup_hover popup_manager popup_switch menu_action

# New enhanced targets
NEW_TARGETS = widget_manager space_visual_helper volume_popup_helper

TARGETS = $(ORIGINAL_TARGETS) $(NEW_TARGETS)

all: $(TARGETS)

# Original programs
clock_widget: clock_widget.c
	$(CC) $(CFLAGS) -o $@ $<

system_info_widget: system_info_widget.c
	$(CC) $(CFLAGS) $(SYSTEM_INFO_LIBS) -lpthread -o $@ $<

system_info_popup_helper: system_info_widget.c
	$(CC) $(CFLAGS) $(SYSTEM_INFO_LIBS) -lpthread -o $@ $<

perf_clock: perf_clock.c
	$(CC) $(PERF_CLOCK_CFLAGS) -o $@ $<

space_manager: space_manager.c
	$(CC) $(CFLAGS) -o $@ $<

submenu_hover: submenu_hover.c
	$(CC) $(CFLAGS) -o $@ $<

popup_anchor: popup_anchor.c
	$(CC) $(CFLAGS) -o $@ $<

popup_hover: popup_hover.c
	$(CC) $(CFLAGS) -o $@ $<

popup_manager: popup_manager.c
	$(CC) $(CFLAGS) -o $@ $<

popup_switch: popup_manager.c
	$(CC) $(CFLAGS) -o $@ $<

menu_action: menu_action.cpp
	$(CXX) $(CXXFLAGS) -o $@ $<

# New enhanced programs
widget_manager: widget_manager.c
	$(CC) $(CFLAGS) -lpthread -o $@ $<

space_visual_helper: space_visual_helper.m
	$(CC) -O2 -Wall -Wextra -fobjc-arc -framework Foundation -o $@ $<

volume_popup_helper: volume_popup_helper.m
	$(CC) -O2 -Wall -Wextra -fobjc-arc -framework Foundation -framework CoreAudio -framework AudioToolbox -o $@ $<

install: $(TARGETS)
	mkdir -p $(INSTALL_DIR)
	@echo "Installing original components..."
	install -m 755 clock_widget $(INSTALL_DIR)/
	install -m 755 system_info_widget $(INSTALL_DIR)/
	install -m 755 system_info_popup_helper $(INSTALL_DIR)/
	install -m 755 perf_clock $(INSTALL_DIR)/
	install -m 755 space_manager $(INSTALL_DIR)/
	install -m 755 submenu_hover $(INSTALL_DIR)/
	install -m 755 popup_anchor $(INSTALL_DIR)/
	install -m 755 popup_hover $(INSTALL_DIR)/
	install -m 755 popup_manager $(INSTALL_DIR)/
	install -m 755 popup_switch $(INSTALL_DIR)/
	install -m 755 menu_action $(INSTALL_DIR)/
	@echo "Installing enhanced components..."
	install -m 755 widget_manager $(INSTALL_DIR)/
	install -m 755 space_visual_helper $(INSTALL_DIR)/
	install -m 755 volume_popup_helper $(INSTALL_DIR)/
	@echo ""
	@echo "=== Installation Complete ==="
	@echo ""
	@echo "Enhanced C components installed to $(INSTALL_DIR)"
	@echo ""
	@echo "New features available:"
	@echo "  • widget_manager  - High-performance widget updates and daemon mode"
	@echo "  • space_visual_helper - Batched visible-space app lookups"
	@echo "  • volume_popup_helper - Native batched volume popup refresh"
	@echo ""
	@echo "To use the new components:"
	@echo "  1. Start widget daemon: $(INSTALL_DIR)/widget_manager daemon &"
	@echo ""

clean:
	rm -f $(TARGETS)

# Development targets
test: $(TARGETS)
	@echo "Testing widget manager..."
	./widget_manager stats
	@echo ""
	@echo "Tests complete!"

.PHONY: all install clean test
