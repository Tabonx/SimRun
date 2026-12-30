extern void run_source_finder(void);
__attribute__((constructor)) static void boot(void) { run_source_finder(); }
