# Builds every helper into one multi-call binary, barista-core, plus one
# symlink per helper name. CMake (top-level CMakeLists.txt) is the main
# build; this makefile is the quick path used by bin/rebuild_sketchybar.sh.

CC = clang
CXX = clang++
CFLAGS = -O2 -Wall -Wextra -DBARISTA_CORE_MULTICALL
CXXFLAGS = -O2 -std=c++17 -Wall -Wextra -DBARISTA_CORE_MULTICALL
FRAMEWORKS = -framework CoreFoundation -framework IOKit -framework SystemConfiguration \
             -framework CoreAudio -framework AudioToolbox -framework Cocoa -framework Foundation
INSTALL_DIR = $(HOME)/.config/sketchybar/bin

C_SOURCES = barista_core.c clock_widget.c file_lock.c perf_clock.c popup_anchor.c \
            popup_hover.c space_manager.c submenu_hover.c popup_manager.c \
            system_info_widget.c widget_manager.c
OBJC_SOURCES = runtime_context_helper.m space_visual_helper.m volume_popup_helper.m
CXX_SOURCES = menu_action.cpp
OBJECTS = $(C_SOURCES:.c=.o) $(OBJC_SOURCES:.m=.o) $(CXX_SOURCES:.cpp=.o)

HELPERS = clock_widget file_lock menu_action perf_clock popup_anchor popup_hover \
          space_manager submenu_hover popup_manager popup_switch system_info_widget \
          system_info_popup_helper widget_manager runtime_context_helper \
          space_visual_helper volume_popup_helper

all: barista-core links

barista-core: $(OBJECTS)
	$(CXX) -o $@ $(OBJECTS) $(FRAMEWORKS) -lpthread

%.o: %.c barista_core.h
	$(CC) $(CFLAGS) -c -o $@ $<

%.o: %.m barista_core.h
	$(CC) $(CFLAGS) -fobjc-arc -c -o $@ $<

%.o: %.cpp barista_core.h
	$(CXX) $(CXXFLAGS) -c -o $@ $<

links: barista-core
	@for helper in $(HELPERS); do ln -sf barista-core $$helper; done

# Copy to a temp name and rename, so a running copy is never overwritten.
install: all
	mkdir -p $(INSTALL_DIR)
	cp barista-core $(INSTALL_DIR)/.barista-core.tmp
	mv -f $(INSTALL_DIR)/.barista-core.tmp $(INSTALL_DIR)/barista-core
	@for helper in $(HELPERS); do ln -sf barista-core $(INSTALL_DIR)/$$helper; done
	@echo "Installed barista-core and $(words $(HELPERS)) helper links to $(INSTALL_DIR)"

clean:
	rm -f barista-core $(OBJECTS) $(HELPERS)

.PHONY: all links install clean
