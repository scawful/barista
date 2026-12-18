#ifndef BARISTA_CORE_H
#define BARISTA_CORE_H

/*
 * Every helper can build two ways:
 *   - standalone: its entry point is main(), as before;
 *   - inside the multi-call barista-core binary (BARISTA_CORE_MULTICALL):
 *     its entry point becomes barista_core_<name>_main(), and
 *     helpers/barista_core.c picks one by argv[0] or by the first argument.
 */
#ifdef BARISTA_CORE_MULTICALL
#define BARISTA_CORE_ENTRY(name) barista_core_##name##_main
#else
#define BARISTA_CORE_ENTRY(name) main
#endif

#endif
