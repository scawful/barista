/*
 * barista-core: one binary for every Barista helper.
 *
 * Run it through a symlink named after a helper (bin/menu_action ->
 * barista-core) and it runs that helper with the arguments unchanged.
 * Run it directly as `barista-core <helper> [args...]` and it runs the
 * helper with argv[0] set to the helper name.
 */
#include <stdio.h>
#include <string.h>

#ifndef BARISTA_CORE_VERSION
#define BARISTA_CORE_VERSION "dev"
#endif

typedef int (*barista_core_entry)(int argc, char **argv);

int barista_core_clock_widget_main(int argc, char *argv[]);
int barista_core_file_lock_main(int argc, char **argv);
int barista_core_menu_action_main(int argc, char *argv[]);
int barista_core_perf_clock_main(int argc, char **argv);
int barista_core_popup_anchor_main(void);
int barista_core_popup_hover_main(void);
int barista_core_space_manager_main(int argc, char *argv[]);
int barista_core_submenu_hover_main(void);

static int run_popup_anchor(int argc, char **argv) {
  (void)argc;
  (void)argv;
  return barista_core_popup_anchor_main();
}

static int run_popup_hover(int argc, char **argv) {
  (void)argc;
  (void)argv;
  return barista_core_popup_hover_main();
}

static int run_submenu_hover(int argc, char **argv) {
  (void)argc;
  (void)argv;
  return barista_core_submenu_hover_main();
}

#ifdef __APPLE__
int barista_core_popup_manager_main(int argc, char **argv);
int barista_core_system_info_widget_main(int argc, char *argv[]);
int barista_core_widget_manager_main(int argc, char *argv[]);
int barista_core_runtime_context_helper_main(int argc, const char *argv[]);
int barista_core_space_visual_helper_main(int argc, const char *argv[]);
int barista_core_volume_popup_helper_main(int argc, const char *argv[]);

static int run_runtime_context_helper(int argc, char **argv) {
  return barista_core_runtime_context_helper_main(argc, (const char **)argv);
}

static int run_space_visual_helper(int argc, char **argv) {
  return barista_core_space_visual_helper_main(argc, (const char **)argv);
}

static int run_volume_popup_helper(int argc, char **argv) {
  return barista_core_volume_popup_helper_main(argc, (const char **)argv);
}
#endif

static const struct {
  const char *name;
  barista_core_entry entry;
} k_helpers[] = {
  {"clock_widget", barista_core_clock_widget_main},
  {"file_lock", barista_core_file_lock_main},
  {"menu_action", barista_core_menu_action_main},
  {"perf_clock", barista_core_perf_clock_main},
  {"popup_anchor", run_popup_anchor},
  {"popup_hover", run_popup_hover},
  {"space_manager", barista_core_space_manager_main},
  {"submenu_hover", run_submenu_hover},
#ifdef __APPLE__
  {"popup_manager", barista_core_popup_manager_main},
  /* Same implementation, separate name so old installs fall back safely. */
  {"popup_switch", barista_core_popup_manager_main},
  {"system_info_widget", barista_core_system_info_widget_main},
  /* Same implementation as system_info_widget, for on-demand popups. */
  {"system_info_popup_helper", barista_core_system_info_widget_main},
  {"widget_manager", barista_core_widget_manager_main},
  {"runtime_context_helper", run_runtime_context_helper},
  {"space_visual_helper", run_space_visual_helper},
  {"volume_popup_helper", run_volume_popup_helper},
#endif
};

static const char *base_name(const char *path) {
  const char *slash = strrchr(path, '/');
  return slash ? slash + 1 : path;
}

static barista_core_entry find_helper(const char *name) {
  for (size_t i = 0; i < sizeof(k_helpers) / sizeof(k_helpers[0]); i++) {
    if (strcmp(k_helpers[i].name, name) == 0) {
      return k_helpers[i].entry;
    }
  }
  return NULL;
}

static void list_helpers(FILE *out) {
  for (size_t i = 0; i < sizeof(k_helpers) / sizeof(k_helpers[0]); i++) {
    fprintf(out, "%s\n", k_helpers[i].name);
  }
}

static void usage(FILE *out) {
  fprintf(out,
          "usage: barista-core <helper> [args...]\n"
          "       barista-core --list | --version | --help\n"
          "Each helper also runs through a symlink with its name.\n");
}

int main(int argc, char **argv) {
  if (argc > 0 && argv[0] != NULL) {
    barista_core_entry entry = find_helper(base_name(argv[0]));
    if (entry != NULL) {
      return entry(argc, argv);
    }
  }

  if (argc < 2) {
    usage(stderr);
    return 64;
  }
  if (strcmp(argv[1], "--list") == 0) {
    list_helpers(stdout);
    return 0;
  }
  if (strcmp(argv[1], "--version") == 0) {
    printf("barista-core %s\n", BARISTA_CORE_VERSION);
    return 0;
  }
  if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0) {
    usage(stdout);
    return 0;
  }

  barista_core_entry entry = find_helper(argv[1]);
  if (entry == NULL) {
    fprintf(stderr, "barista-core: unknown helper: %s\n", argv[1]);
    usage(stderr);
    return 64;
  }
  return entry(argc - 1, argv + 1);
}
