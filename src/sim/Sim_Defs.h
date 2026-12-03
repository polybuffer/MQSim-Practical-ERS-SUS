#ifndef DEFINITIONS_H
#define DEFINITIONS_H

#include<cstdint>
#include<string>
#include<iostream>

#define MLC_TLC_GC_THRESHOLD (false)

#define SET_PRECONDION_TO_UNIFORM_RND (false) // Trace-base WL  
#define MULTI_PROCESS_IO_GEN  (false)
#define ACT_SIMULATION        (false)
	#define ACT_STRESS_CHECK_ENABLE   (false)

#define ERS_CANCEL_ENABLE             (true)
	#define ERS_CANCEL_TO_ENABLE      (true)
	#define ERS_DEFER_SUS_ENABLE      (true)
	// T-ES timeout definition (only used when ERS_CANCEL_TO_ENABLE):
	//   false: original code - a WRITE request waiting in the DRAM queue >= N ms (checked on new request arrival)
	//   true : paper definition - any ERASE (running or suspended) whose first start on the die was >= N ms ago;
	//          while such an erase exists, ALL chips use D-ES. Checked at every suspend decision.
	#define ERS_TO_BY_ERASE_AGE       (false)
	#define ERS_IDEAL_SUS_ENABLE      (false)
	#define ERS_SUS_FAST12            (false)
	// ES resume penalty (only used when ERS_SUS_FAST12):
	//   false: original code - a resumed erase continues at no cost
	//   true : every resume re-asserts the erase pulse for an extra Suspend_Erase_Time (100us) before it makes progress;
	//          if it is suspended again within that time, it has made no progress.
	//          The read that triggers the suspension still pays Suspend_Erase_Time, as in the original code.
	#define ERS_FAST12_RESUME_PENALTY (false)

	#define ADAPTIVE_RPS_SCH_ENABLE   (false)

#define PGM_SUS_ENABLE        (false)

// Fixes for sub-page (unaligned) accesses in Data_Cache_Manager_Flash_Advanced. The original code assumes that every write
// covers a full page; both are false in the original code and have no effect when all writes are full pages (e.g. FIO 4KB).
//   FIX_CHIP_BUFFER_MERGE : a write that hits an LPA already waiting in the chip buffer merges its sectors into the buffered
//                           write (original code drops them and only keeps the sectors of the first write)
//   FIX_PARTIAL_READ_CHECK: a read that is only partially (or not) covered by its cache slot gets the same "no L2P entry or
//                           locked by GC -> serve from cache" check as a read that misses in the cache
#define FIX_CHIP_BUFFER_MERGE  (false)
#define FIX_PARTIAL_READ_CHECK (false)

// Diagnostic counters for the stall/deadlock investigation (no behavior change). They are only compiled in when true.
#define DBG_STALL_COUNTERS     (false)
// Buffer occupancy / per-write latency breakdown (no behavior change). Requires DBG_STALL_COUNTERS (uses its leak counter).
#define DBG_BUFFER_STATS       (false)
// A user write parked behind a GC barrier is deleted on unlock in the original code: it is never programmed and never reported
// to the data cache, so its back-pressure budget and cache slot are never released. When true, such writes are re-translated
// and submitted after the unlock, so they are programmed and complete through the normal path.
#define FIX_BARRIER_WRITE_REDISPATCH (false)
// A user read parked behind a GC barrier is deleted on unlock in the original code without completing its user request (lost read).
// When true, such reads are re-translated (to the page's new location) and submitted, so they complete through the normal path.
#define FIX_BARRIER_READ_REDISPATCH (false)
// A GC that was postponed (user I/O still active on the victim) is resumed later in GC_and_WL_Unit_Base, but the original code never
// submits its erase, so the block stays in Ongoing_erase_operations forever (GC slots leak; can deadlock). When true, the erase is
// submitted on resume, and a block whose GC was already resumed is not resumed a second time.
#define FIX_GC_RESUME_SUBMIT_ERASE (false)
// A user write whose plane was running out of free pages is parked in Write_transactions_for_overfull_planes. When an erase frees
// space, Start_servicing_writes_for_overfull_plane re-translates it without checking the GC barrier, although GC may have locked
// its LPA in the meantime. The LPA is then remapped while GC is moving it, and GC stops the simulation with
// "Inconsistency found when moving a page for GC/WL!". When true, such a write is moved behind the LPA barrier instead, like the
// other two write paths do, and is re-dispatched on unlock (requires FIX_BARRIER_WRITE_REDISPATCH, otherwise it would be lost).
// Counter gnOverfullResumeLockedCount: with the fix, writes moved behind the barrier; without the fix (DBG_STALL_COUNTERS),
// writes re-translated while their LPA was locked (each one leads to the error above, unless GC already read the page).
#define FIX_OVERFULL_RESUME_BARRIER (false)
#if (FIX_OVERFULL_RESUME_BARRIER && !FIX_BARRIER_WRITE_REDISPATCH)
#error "FIX_OVERFULL_RESUME_BARRIER requires FIX_BARRIER_WRITE_REDISPATCH (writes parked behind a barrier are deleted on unlock otherwise)"
#endif
// A partial-page write needs an update read of the old page (Address_Mapping_Unit_Page_Level.cpp, RelatedWrite != NULL). In the
// original code these update reads enter the same FIFO UserReadTRQueue as host reads, so when many waiting writes are released at
// once (e.g. Start_servicing_writes_for_overfull_plane) hundreds of update reads queue on one chip and host reads wait behind them
// for several ms. When true, a host read (RelatedWrite == NULL) is inserted in TSU_OutOfOrder ahead of the queued update reads
// (FIFO among host reads and among update reads is kept). Counter gnUserReadAheadOfUpdateCount: host reads placed ahead of at least
// one update read.
#define FIX_USER_READ_PRIORITY (false)
// Data_Cache_Manager_Flash_Advanced::write_to_destage_buffer allocates a std::list for evicted cache slots on every call, but only
// hands it on when something was evicted; otherwise it is never deleted (32 bytes leaked per call). Every completed write calls
// write_to_destage_buffer once for each request waiting for a DRAM slot, so with a long waiting queue (I-ES on TPC-C) the leak grows
// as waiting x completions and exhausted >140 GB. When true, the unused list is deleted. No behavior change.
#define FIX_DESTAGE_LIST_LEAK (false)
// Speed-up only, results must be identical. Every completed write calls write_to_destage_buffer for each request waiting for a DRAM
// slot, even when those requests are blocked because the chip buffers (rings) of all their pages are full. A blocked request can only
// make progress after a ring of one of its chips has popped an entry (that is also the only way its LPAs can enter the cache or the
// chip buffer, given WRITE_CACHE mode). When true, a request that made no progress remembers the sum of the pop counters of its chips;
// it is skipped while that sum is unchanged and the call could not flush anything either (flush_order empty or back pressure full).
// A skipped call would not have changed any state. Counter gnDestageSkipCount: skipped calls.
#define OPT_DESTAGE_SKIP_BLOCKED (false)
// Diagnostic GC/WA timeline (no behavior change, counters only). Every 60 simulated seconds (at the first host completion after the
// window boundary) one "GCW ..." line with cumulative counters and one "GCW_SUM ..." line with per-window derived values are printed;
// "GCW_FINAL"/"GCW_SUM_FINAL" at the end. Records: program commands by page count x source, issued/completed program pages by source,
// TSU write batching (why candidates were not merged), logical occupancy, page/block states, preconditioned blocks not yet erased,
// GC victim valid-page distribution by block origin, host writes and a log2 latency histogram. See sim/Dbg_GC_Timeline.h.
#define DBG_GC_TIMELINE        (false)
// When true, the per-request host logs (<workload>.IO_Flow.No_<n>.log_read / log_write) are not opened or written.
// The periodic response-time log (<workload>.IO_Flow.No_<n>.log) is kept. No behavior change.
#define DBG_NO_REQ_LOG         (false)



typedef uint64_t sim_time_type;
typedef uint16_t stream_id_type;
typedef sim_time_type data_timestamp_type;

#define INVALID_TIME 18446744073709551615ULL
#define T0 0
#define INVALID_TIME_STAMP 18446744073709551615ULL
#define MAXIMUM_TIME 18446744073709551615ULL
#define ONE_SECOND 1000000000
typedef std::string sim_object_id_type;

#define CurrentTimeStamp Simulator->Time()
#define PRINT_ERROR(MSG) {\
							std::cerr << "ERROR:" ;\
							std::cerr << MSG << std::endl; \
							std::cin.get();\
							exit(1);\
						 }
#define PRINT_ERROR_NO_CIN(MSG) {\
							std::cerr << "ERROR:" ;\
							std::cerr << MSG << std::endl; \
							exit(1);\
						 }

#define PRINT_MESSAGE(M) std::cout << M << std::endl;
#define DEBUG(M) //std::cout<<M<<std::endl;
#define DEBUG2(M) //std::cout<<M<<std::endl;

#define DCACHE_DEBUG(M) (std::cout << "D-CACHE_DEBUG : " << M << std::endl)

#define SIM_TIME_TO_MICROSECONDS_COEFF 1000
#define SIM_TIME_TO_SECONDS_COEFF 1000000000
#define SIM_TIME_TO_MS_COEFF 1000000

#define INCREMENTAL_GC (true)
#define BACK_PRESSUER_BUF_MAG (128)  // author's value; back-pressure budget = channels*chips*dies*planes*sectors_per_page * this (=131072 sectors)
#define CHIP_BUFFER_SIZE (2048)       // author's value; ring entries per chip buffer in Data_Cache_Manager_Flash_Advanced (usable = size-1); must be a multiple of 8 and >= 16
#define ERS_SUS_DIST_COUNT   (2000)

#define ERS_TIME_PER_LOOP (1000000)

#define ACT_SMALL_DIV (2000)
#define ACT_LARGE_DIV  (24)
#define ACT_STRESS_TO (10000000000)


extern sim_time_type gnACTLargeReadCount;
extern sim_time_type gnACTLargeWriteCount;
extern sim_time_type gnACTSmallReadCount;

extern bool READ_PRIO_SCH;

extern size_t gnERSSuspendOffCount;
extern unsigned int ERS_SUS_TO_Time_MS; 	   
extern unsigned int ACT_MAG_COUNT;

extern size_t gnErsSusToCount[];


extern size_t gnERSSusCount;
extern size_t gnDefERSCount;
extern size_t gnTotalERSCount;

// Erase age statistics (age = finish time - first start time on die, includes the 5ms erase itself)
#define ERS_AGE_BUCKETS (6)                    // <8, 8-16, 16-32, 32-64, 64-128, >=128 ms
extern size_t gnErsAgeHist[ERS_AGE_BUCKETS];
extern sim_time_type gnErsAgeMax;
extern size_t gnErsAgeOverTOCount;             // erases whose age reached N (ERS_SUS_TO_Time_MS)
extern size_t gnTESDeferSuspendCount;          // suspensions executed while T-ES was in D-ES mode
extern size_t gnESResumeCount;                 // ERS_FAST12_RESUME_PENALTY: erase resumes
extern size_t gnOverfullResumeLockedCount;     // FIX_OVERFULL_RESUME_BARRIER / DBG_STALL_COUNTERS: see the macro above
extern size_t gnDestageSkipCount;              // OPT_DESTAGE_SKIP_BLOCKED: write_to_destage_buffer calls skipped for blocked requests
extern size_t gnUserReadAheadOfUpdateCount;    // FIX_USER_READ_PRIORITY: host reads inserted ahead of queued update reads
extern size_t gnESNoProgressCount;            // ERS_FAST12_RESUME_PENALTY: erase suspended again within the penalty (no progress)
extern size_t gnChipBufferMergeCount;         // FIX_CHIP_BUFFER_MERGE: buffered writes that gained sectors
#if (DBG_STALL_COUNTERS)
extern size_t gnDbgGCPostponed;        // GC candidate chosen but postponed (ongoing user reads/programs on the block)
extern size_t gnDbgGCResumed;          // postponed GC resumed later (the original code never submits its erase)
extern size_t gnDbgParkedRead;         // user reads parked behind an LPA barrier
extern size_t gnDbgParkedWrite;        // user writes parked behind an LPA barrier
extern size_t gnDbgDeletedRead;        // parked reads deleted on unlock without notifying the data cache
extern size_t gnDbgDeletedWrite;       // parked writes deleted on unlock without notifying the data cache
extern size_t gnDbgDeletedWriteSectors;
extern size_t gnDbgOverfullWaiting;    // writes currently waiting for a free block (planes that are out of free pages)
extern size_t gnDbgBackPressureDepth;  // current back pressure buffer usage (sectors)
extern size_t gnDbgBackPressureLimit;
extern void Dbg_stall_dump(bool final);
extern void Dbg_plane_snapshot(const char* tag);   // per-plane valid/invalid/free pages and free blocks
extern void Dbg_gc_report();                      // GC victim valid pages, migration cost and GC latency
// Erase-suspend diagnostics (T-ES slow reads): commands started on a die that still holds a suspended command, a suspension
// of a die that already holds one, suspensions that leave the chip-level HasSuspend flag false. Rare events are printed as
// DBG_SUSP lines. A user read dispatched to the chip > 1 ms after it was issued prints DBG_SLOWREAD with the chip's last
// 16 commands/resumes (time, kind, flags), see NVM_PHY_ONFI_NVDDR2.cpp.
extern size_t gnDbgSuspStartWrite, gnDbgSuspStartErase, gnDbgSuspOverwrite, gnDbgSuspNoChipFlag, gnDbgSlowReadDispatch;
#endif
extern size_t gnPartialReadCheckCount;        // FIX_PARTIAL_READ_CHECK: page reads served from cache by the added check


#endif // !DEFINITIONS_H
