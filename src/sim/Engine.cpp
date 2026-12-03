#include <stdexcept>
#include "Engine.h"
#include "Dbg_Buffer_Stats.h"
#include "../utils/Logical_Address_Partitioning_Unit.h"

size_t gnCurrentUserWriteIssueCount = 0;
size_t gnUserPGMPageIssueCount = 0;
size_t gnGCPGMPageIssueCount = 0;
size_t gnONFI_PGM_CompleteCount = 0;
size_t gnUserPageLockedCount = 0;
size_t gnUserpageLockedCount_Mapper = 0;
size_t gnUserpageLockedCount_Mapper_Read = 0;
size_t gnUserPGMSkipCount = 0;
size_t gnCacheEvictionPageCount = 0;
bool gnStartPrint = false;
size_t gnERSSuspendOffCount = 0;

size_t gnErsSusToCount[20] = {0, };
size_t gnERSSusCount = 0;
size_t gnDefERSCount = 0;
size_t gnTotalERSCount = 0;

size_t gnErsAgeHist[ERS_AGE_BUCKETS] = {0, };
sim_time_type gnErsAgeMax = 0;
size_t gnErsAgeOverTOCount = 0;
size_t gnTESDeferSuspendCount = 0;
size_t gnESResumeCount = 0;
size_t gnESNoProgressCount = 0;
size_t gnOverfullResumeLockedCount = 0;
size_t gnUserReadAheadOfUpdateCount = 0;
size_t gnDestageSkipCount = 0;
#if (DBG_BUFFER_STATS)
#if (!DBG_STALL_COUNTERS)
#error "DBG_BUFFER_STATS requires DBG_STALL_COUNTERS"
#endif
std::unordered_map<uint16_t, Dbg_Write_Trace> gDbgWriteTrace;
size_t gnDbgHostWritePages = 0, gnDbgCoalesceCacheHit = 0, gnDbgCoalesceRingDup = 0, gnDbgGCWritePagesDone = 0, gnDbgGCStarted = 0;
sim_time_type gDbgNextWindow = 0;
size_t gnDbgRingRejectTr = 0, gnDbgRingBlockedReq = 0, gnDbgFlushedWritePages = 0, gnDbgEvictWritePages = 0, gnDbgCompletedWritePages = 0, gnDbgRedispatchedWrite = 0, gnDbgRedispatchedRead = 0;
static unsigned int sDbgRingWindowMax = 0;
static size_t sDbgBpWindowMax = 0;
static const char* sDbgRingBucketName[DBG_RING_BUCKETS] = { "0", "1-7", "8-15", "16-63", "64-255", "256-1023", "1024..full-1", "full" };
static struct {
	bool used = false; unsigned int occ = 0, max = 0, cap = 0; sim_time_type last = 0;
	long double area = 0; sim_time_type bucket_time[DBG_RING_BUCKETS] = { 0 }; size_t full_count = 0;
} sDbgRing[DBG_MAX_CHIP_BUFFERS];
static int dbg_ring_bucket(unsigned int n, unsigned int cap)
{
	if (cap > 0 && n >= cap) return 7;
	if (n == 0) return 0; if (n < 8) return 1; if (n < 16) return 2; if (n < 64) return 3; if (n < 256) return 4; if (n < 1024) return 5; return 6;
}
void Dbg_ring_update(unsigned int chip, unsigned int new_occupancy, unsigned int ring_capacity)
{
	if (chip >= DBG_MAX_CHIP_BUFFERS) return;
	auto& r = sDbgRing[chip];
	sim_time_type now = Simulator->Time();
	r.used = true; r.cap = ring_capacity;
	r.area += (long double)r.occ * (now - r.last);
	r.bucket_time[dbg_ring_bucket(r.occ, r.cap)] += now - r.last;
	if (new_occupancy >= ring_capacity && r.occ < ring_capacity) r.full_count++;
	r.occ = new_occupancy; r.last = now;
	if (new_occupancy > r.max) r.max = new_occupancy;
	if (new_occupancy > sDbgRingWindowMax) sDbgRingWindowMax = new_occupancy;
}
static struct {
	size_t depth = 0, net = 0, max_depth = 0, max_net = 0, limit = 0; sim_time_type last = 0;
	long double area_depth = 0, area_net = 0; sim_time_type time_at_limit = 0; size_t at_limit_episodes = 0; bool at_limit = false;
	bool pending = false; sim_time_type pending_since = 0, pending_time = 0, pending_max = 0; size_t pending_episodes = 0;
} sDbgBp;
void Dbg_bp_update(size_t depth, size_t limit, size_t leaked)
{
	sim_time_type now = Simulator->Time();
	auto& b = sDbgBp;
	b.area_depth += (long double)b.depth * (now - b.last);
	b.area_net += (long double)b.net * (now - b.last);
	if (b.at_limit) b.time_at_limit += now - b.last;
	b.last = now; b.limit = limit;
	b.depth = depth; b.net = depth > leaked ? depth - leaked : 0;
	if (b.depth > b.max_depth) b.max_depth = b.depth;
	if (b.depth > sDbgBpWindowMax) sDbgBpWindowMax = b.depth;
	if (b.net > b.max_net) b.max_net = b.net;
	bool at = depth + 8 >= limit;//the flush check in write_to_destage_buffer refuses a stripe when limit <= depth + n_planes_per_chip
	if (at && !b.at_limit) b.at_limit_episodes++;
	b.at_limit = at;
}
void Dbg_bp_flush_pending(bool pending)
{
	sim_time_type now = Simulator->Time();
	auto& b = sDbgBp;
	if (pending && !b.pending) { b.pending = true; b.pending_since = now; b.pending_episodes++; }
	else if (!pending && b.pending)
	{
		b.pending = false; b.pending_time += now - b.pending_since;
		if (now - b.pending_since > b.pending_max) b.pending_max = now - b.pending_since;
	}
}
void Dbg_buffer_cumulative(long double& bp_area, size_t& bp_window_max, long double& ring_area, unsigned int& ring_window_max,
	sim_time_type& bp_at_limit_ns, sim_time_type& flush_pending_ns)
{
	sim_time_type now = Simulator->Time();
	ring_area = 0;
	for (unsigned int c = 0; c < DBG_MAX_CHIP_BUFFERS; c++)
		if (sDbgRing[c].used)
			ring_area += sDbgRing[c].area + (long double)sDbgRing[c].occ * (now - sDbgRing[c].last);
	auto& b = sDbgBp;
	bp_area = b.area_depth + (long double)b.depth * (now - b.last);
	bp_at_limit_ns = b.time_at_limit + (b.at_limit ? now - b.last : 0);
	flush_pending_ns = b.pending_time + (b.pending ? now - b.pending_since : 0);
	bp_window_max = sDbgBpWindowMax; sDbgBpWindowMax = b.depth;
	ring_window_max = sDbgRingWindowMax; sDbgRingWindowMax = 0;
	for (unsigned int c = 0; c < DBG_MAX_CHIP_BUFFERS; c++) if (sDbgRing[c].used && sDbgRing[c].occ > sDbgRingWindowMax) sDbgRingWindowMax = sDbgRing[c].occ;
}
void Dbg_buffer_report()
{
	sim_time_type now = Simulator->Time();
	for (unsigned int c = 0; c < DBG_MAX_CHIP_BUFFERS; c++)
		if (sDbgRing[c].used) Dbg_ring_update(c, sDbgRing[c].occ, sDbgRing[c].cap);//close the open interval at the end time
	Dbg_bp_update(sDbgBp.depth, sDbgBp.limit, sDbgBp.depth - sDbgBp.net);
	Dbg_bp_flush_pending(sDbgBp.pending);
	if (sDbgBp.pending) { sDbgBp.pending_time += 0; }
	std::cout << "DBG_BUF end_t_ns " << now << " ring_reject_pages " << gnDbgRingRejectTr << " ring_blocked_requests " << gnDbgRingBlockedReq
		<< " flushed_write_pages " << gnDbgFlushedWritePages << " evicted_write_pages " << gnDbgEvictWritePages
		<< " completed_write_pages " << gnDbgCompletedWritePages << " redispatched_writes " << gnDbgRedispatchedWrite << " redispatched_reads " << gnDbgRedispatchedRead << std::endl;
	for (unsigned int c = 0; c < DBG_MAX_CHIP_BUFFERS; c++)
	{
		auto& r = sDbgRing[c];
		if (!r.used) continue;
		std::cout << "DBG_RING chip " << c << " cap " << r.cap << " mean " << (double)(r.area / (long double)(now ? now : 1)) << " max " << r.max
			<< " full_episodes " << r.full_count << " time_share";
		for (int k = 0; k < DBG_RING_BUCKETS; k++)
			std::cout << " " << sDbgRingBucketName[k] << "=" << (double)r.bucket_time[k] / (double)(now ? now : 1);
		std::cout << std::endl;
	}
	auto& b = sDbgBp;
	std::cout << "DBG_BP limit " << b.limit << " mean_depth " << (double)(b.area_depth / (long double)(now ? now : 1)) << " max_depth " << b.max_depth
		<< " mean_net_of_leak " << (double)(b.area_net / (long double)(now ? now : 1)) << " max_net_of_leak " << b.max_net
		<< " at_limit_episodes " << b.at_limit_episodes << " time_at_limit_ns " << b.time_at_limit
		<< " flush_pending_episodes " << b.pending_episodes << " flush_pending_ns " << b.pending_time << " flush_pending_max_ns " << b.pending_max << std::endl;
}
#endif
#if (DBG_STALL_COUNTERS)
size_t gnDbgGCPostponed = 0, gnDbgGCResumed = 0;
size_t gnDbgParkedRead = 0, gnDbgParkedWrite = 0, gnDbgDeletedRead = 0, gnDbgDeletedWrite = 0, gnDbgDeletedWriteSectors = 0;
size_t gnDbgOverfullWaiting = 0, gnDbgBackPressureDepth = 0, gnDbgBackPressureLimit = 0;
size_t gnDbgSuspStartWrite = 0, gnDbgSuspStartErase = 0, gnDbgSuspOverwrite = 0, gnDbgSuspNoChipFlag = 0;
size_t gnDbgSlowReadDispatch = 0;
#endif
#if (FIX_CHIP_BUFFER_MERGE)
size_t gnChipBufferMergeCount = 0;
#endif
#if (FIX_PARTIAL_READ_CHECK)
size_t gnPartialReadCheckCount = 0;
#endif


#if (ERS_CANCEL_ENABLE)
	#if (ADAPTIVE_RPS_SCH_ENABLE)
		bool READ_PRIO_SCH = true;
	#endif
#else
	#if (ADAPTIVE_RPS_SCH_ENABLE)
		bool READ_PRIO_SCH = false;	
	#endif
#endif

unsigned int ERS_SUS_TO_Time_MS = 0;
unsigned int ACT_MAG_COUNT = 0;

sim_time_type gnACTLargeReadCount = 0;
sim_time_type gnACTLargeWriteCount = 0;
sim_time_type gnACTSmallReadCount = 0;




namespace MQSimEngine
{
	Engine* Engine::_instance = NULL;

	Engine* Engine::Instance() {
		if (_instance == 0) {
			_instance = new Engine;
		}
		return _instance;
	}

	void Engine::Reset()
	{
		_EventList->Clear();
		_ObjectList.clear();
		_sim_time = 0;
		stop = false;
		started = false;
		Utils::Logical_Address_Partitioning_Unit::Reset();
	}


	//Add an object to the simulator object list
	void Engine::AddObject(Sim_Object* obj)
	{
		if (_ObjectList.find(obj->ID()) != _ObjectList.end())
			throw std::invalid_argument("Duplicate object key: " + obj->ID());
		_ObjectList.insert(std::pair<sim_object_id_type, Sim_Object*>(obj->ID(), obj));
	}
	
	Sim_Object* Engine::GetObject(sim_object_id_type object_id)
	{
		auto itr = _ObjectList.find(object_id);
		if (itr == _ObjectList.end())
			return NULL;
		return (*itr).second;
	}

	void Engine::RemoveObject(Sim_Object* obj)
	{
		std::unordered_map<sim_object_id_type, Sim_Object*>::iterator it = _ObjectList.find(obj->ID());
		if (it == _ObjectList.end())
			throw std::invalid_argument("Removing an unregistered object.");
		_ObjectList.erase(it);
	}

	/// This is the main method of simulator which starts simulation process.
	void Engine::Start_simulation()
	{
		started = true;

		for(std::unordered_map<sim_object_id_type, Sim_Object*>::iterator obj = _ObjectList.begin();
			obj != _ObjectList.end();
			++obj)
		{
			if (!obj->second->IsTriggersSetUp())
				obj->second->Setup_triggers();
		}

		for (std::unordered_map<sim_object_id_type, Sim_Object*>::iterator obj = _ObjectList.begin();
			obj != _ObjectList.end();
			++obj)
		{
			obj->second->Validate_simulation_config();
		}
		
		for (std::unordered_map<sim_object_id_type, Sim_Object*>::iterator obj = _ObjectList.begin();
			obj != _ObjectList.end();
			++obj)
		{
			obj->second->Start_simulation();
		}
		
		Sim_Event* ev = NULL;
		while (true)
		{
			if (_EventList->Count == 0 || stop)
				break;

			EventTreeNode* minNode = _EventList->Get_min_node();
			ev = minNode->FirstSimEvent;

			_sim_time = ev->Fire_time;

			while (ev != NULL)
			{
				if(!ev->Ignore)
					ev->Target_sim_object->Execute_simulator_event(ev);
				Sim_Event* consumed_event = ev;
				ev = ev->Next_event;
				delete consumed_event;
			}
			_EventList->Remove(minNode);

			if(!_EventList -> Count)
			{
				std::cout << "The simlator engine is stop!\n";
			}
		}
	}

	void Engine::Stop_simulation()
	{
		stop = true;
	}

	bool Engine::Has_started()
	{
		return started;
	}

	sim_time_type Engine::Time()
	{
/*
		if ( _sim_time > 51910000000)
			gnStartPrint = true;
*/

		return _sim_time;
	}

	Sim_Event* Engine::Register_sim_event(sim_time_type fireTime, Sim_Object* targetObject, void* parameters, int type)
	{
		Sim_Event* ev = new Sim_Event(fireTime, targetObject, parameters, type);
		DEBUG("RegisterEvent " << fireTime << " " << targetObject)
		_EventList->Insert_sim_event(ev);
		return ev;
	}

	void Engine::Ignore_sim_event(Sim_Event* ev)
	{
		ev->Ignore = true;
	}

	bool Engine::Is_integrated_execution_mode()
	{
		return false;
	}
}