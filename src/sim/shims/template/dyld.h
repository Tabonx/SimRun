// dyld.h: dyld's insides, found through the symbol tables of the dyld images in this process.
#pragma once
#include <mach/mach.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <stdbool.h>

const struct mach_header_64 *SimDyld(const void *caller);   // `caller`: an address in dyld_sim
void *DyldSymbol(const struct mach_header_64 *dyld, const char *name);
// Speeds up the search for libraries of the dyld_sim at `dyld` in `task`. False: another dyld_sim, which stays as slow as it is.
bool SpeedUpPathSearch(mach_port_t task, vm_address_t dyld);
