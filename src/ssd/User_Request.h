#ifndef USER_REQUEST_H
#define USER_REQUEST_H

#include <string>
#include <list>
#include "SSD_Defs.h"
#include "../sim/Sim_Defs.h"
#include "Host_Interface_Defs.h"
#include "NVM_Transaction.h"

namespace SSD_Components
{
	enum class UserRequestType { READ, WRITE };
	class NVM_Transaction;
	class User_Request
	{
	public:
		User_Request();
		IO_Flow_Priority_Class Priority_class;
		io_request_id_type ID;
		LHA_type Start_LBA;

		sim_time_type STAT_InitiationTime;
		sim_time_type STAT_ResponseTime;
		std::list<NVM_Transaction*> Transaction_list;
		unsigned int Sectors_serviced_from_cache;

		unsigned int Size_in_byte;
		unsigned int SizeInSectors;
		UserRequestType Type;
		stream_id_type Stream_id;
		bool ToBeIgnored;
		void* IO_command_info;//used to store host I/O command info
		void* Data;

		bool bNeedERSSuspensionOff;
#if (OPT_DESTAGE_SKIP_BLOCKED)
		bool Destage_blocked = false;   //the last write_to_destage_buffer call made no progress (all pages rejected by full rings)
		size_t Destage_blocked_sig = 0; //sum of the ring pop counters of its chips at that time
#endif
#if (DBG_BUFFER_STATS)
		sim_time_type Dbg_data_arrived = 0, Dbg_last_dram_submit = 0, Dbg_last_dram_start = 0;
		unsigned int Dbg_ring_rejects = 0;
#endif
		
	private:
		static unsigned int lastId;
	};
}

#endif // !USER_REQUEST_H
