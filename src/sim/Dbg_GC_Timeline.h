#ifndef DBG_GC_TIMELINE_H
#define DBG_GC_TIMELINE_H

// GC / write-amplification timeline (only compiled when DBG_GC_TIMELINE is true). Counters only: nothing here changes simulator
// behavior. The counters are defined and reported in ssd/GC_and_WL_Unit_Base.cpp.
//
// Definitions used in the report:
//   issued program page    : a write transaction contained in a program command sent to a chip (NVM_PHY_ONFI_NVDDR2::Send_command_to_chip)
//   completed program page : a write transaction whose program command finished on the chip (handle_ready_signal_from_chip)
//   source                 : USERIO = flushed from the chip buffers (user data), GC_WL = GC page movement, CACHE = DRAM cache eviction
//   host write             : a host write request whose completion entry reached the host (data is in the DRAM cache, not
//                            necessarily on flash yet)
//   WA_issued   = (user + cache + gc issued pages) / (user + cache issued pages)
//   WA_done     = (user + cache + gc completed pages) / (user + cache completed pages)
//   WA_host     = (all completed program pages) / (completed host write pages)
//   DW_host     = completed host write pages / logical pages (drive writes)

#include "Sim_Defs.h"

#if (DBG_GC_TIMELINE)
#include <cstddef>

#define GCW_WINDOW_NS (60ULL * 1000000000ULL)
#define GCW_MAX_PLANES 8        // program commands with more planes than this are counted in the last column
#define GCW_VALID_BIN 32        // valid pages per block are histogrammed in bins of 32 pages
#define GCW_VALID_BINS 25       // 0..768 valid pages -> bins 0..24 (bin 24 = exactly 768)
#define GCW_LAT_BINS 32         // host latency: bin 0 = < 1 us, bin k = [2^(k-1), 2^k) us

enum { GCW_SRC_USER = 0, GCW_SRC_GC = 1, GCW_SRC_CACHE = 2, GCW_SRC_MIXED = 3, GCW_SRC_CLASSES = 4 };

extern size_t gGcwProgCmd[GCW_SRC_CLASSES][GCW_MAX_PLANES + 1];// issued program commands: [source class][pages in the command]
extern size_t gGcwProgPagesIssued[3];                          // issued program pages by source (user, gc, cache)
extern size_t gGcwProgPagesDone[3];                            // completed program pages by source
extern size_t gGcwTsuWriteCmds;                                // write commands built by TSU_OutOfOrder::service_write_transaction
extern size_t gGcwTsuQueued;                                   // sum over those commands of the queued writes of the chip (user+gc) at decision time
extern size_t gGcwTsuQueuedBelowPlanes;                        // commands decided when fewer writes than planes were queued
extern size_t gGcwTsuSkipPage, gGcwTsuSkipPlane, gGcwTsuSkipRelatedRead, gGcwTsuSkipDie;// queued writes not merged, by reason
extern size_t gGcwPrecondLpas;                                 // LPAs mapped by preconditioning
extern size_t gGcwFirstWrites;                                 // LPAs written to flash for the first time during the run
extern size_t gGcwVictims[2][GCW_VALID_BINS];                  // GC victims at selection: [0 = written in the run, 1 = preconditioned][valid bin]
extern size_t gGcwVictimValidSum[2];
extern size_t gGcwErasedBlocks, gGcwErasedPrecondBlocks;      // Block_Pool_Slot_Type::Erase calls (all / preconditioned blocks)
extern size_t gGcwHostWriteReqs, gGcwHostWriteSectors, gGcwHostReadReqs, gGcwHostReadSectors;
extern long double gGcwHostLatSum;                             // sum of device response times of completed host requests (ns)
extern size_t gGcwHostLat[GCW_LAT_BINS];
extern sim_time_type gGcwNextWindow;

void Gcw_window_report();//prints GCW + GCW_SUM for the window that just ended (defined in GC_and_WL_Unit_Base.cpp)
void Gcw_window_final(); //prints GCW_FINAL + GCW_SUM_FINAL at the end of the simulation

inline unsigned int Gcw_valid_bin(unsigned int valid_pages) { unsigned int b = valid_pages / GCW_VALID_BIN; return b < GCW_VALID_BINS ? b : GCW_VALID_BINS - 1; }
inline unsigned int Gcw_lat_bin(sim_time_type ns)
{
	sim_time_type us = ns / 1000;
	unsigned int b = 0;
	while (us > 0 && b < GCW_LAT_BINS - 1) { us >>= 1; b++; }
	return b;
}

#define GCW_WINDOW_CHECK() { if (Simulator->Time() >= gGcwNextWindow) Gcw_window_report(); }
#endif

#endif // !DBG_GC_TIMELINE_H
