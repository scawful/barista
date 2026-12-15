// Compile only in an isolated test run. A scratch path does not redirect
// dev.barista.shared, the visit store or zoxide.
#if !BARISTA_DISPOSABLE_TESTS
#error("Use scripts/check_barista_agent.py in a disposable macOS login. See native/BaristaAgent/README.md.")
#endif
