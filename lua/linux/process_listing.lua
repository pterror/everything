-- The running processes of this computer as a list, for create_process_listing of computer.platform_interface.
local libc = require("c.libc")
local linux_files = require("linux.files")
local memories = require("bind.memory")
local proc_and_sys = require("linux.proc_and_sys")
local process_applications = require("processes.process_application")
local process_rows = require("processes.process_rows")
local processes = require("processes.processes")
local program_rows = require("processes.program_rows")
local results = require("results")
local signals = require("processes.signals")
local socket_event_loops = require("linux.socket_event_loop")
local watcher = require("linux.watcher")

-- root: The folder of the program's files, which contains data/kernel/facts.tsv.
--: ProcessListingDependencies = {
--:   c = libc.Library,
--:   memory = memories.Memory,
--:   socket_event_loop = socket_event_loops.SocketEventLoop,
--:   now_ms = Function({}, { Number }),
--:   root = String,
--: }
--: is_data_type(ProcessListingDependencies)

local READ_BUFFER_BYTES = 4096

local M = {}

-- Returns create_process_listing(get_interval_ms, find_process_application). Users that only a directory service knows, and not /etc/passwd, are shown by their ID.
function M.create_process_listing_opener(dependencies)
	--: is(dependencies, ProcessListingDependencies)
	--: returns(Function({ Function({}, { Number }), process_applications.FindProcessApplication }, { program_rows.Listing }))
	local c, memory = dependencies.c, dependencies.memory
	return function(get_interval_ms, find_process_application)
		--: is(get_interval_ms, Function({}, { Number })); is(find_process_application, process_applications.FindProcessApplication)
		local files = linux_files(c, memory)
		local kernel_info = proc_and_sys.create_kernel_info({ c = c, memory = memory, documentation_facts = files.read_file(dependencies.root .. "/data/kernel/facts.tsv") or "" })
		local event_loop = { now_ms = dependencies.now_ms, schedule = dependencies.socket_event_loop.schedule } --: is(event_loop, results.EventLoop)
		local buffer = memory.Bytes(READ_BUFFER_BYTES)
		-- For the short files in /proc, such as stat, status and io. Needs only three system calls for each.
		local function read_short_file(path)
			--: is(path, String)
			--: returns(Optional(String))
			local fd = c.open(path, c.O_RDONLY + c.O_CLOEXEC + c.O_NONBLOCK)
			if not fd then return nil end
			local read_bytes = c.read(fd, buffer)
			c.close(fd)
			if read_bytes == READ_BUFFER_BYTES then return (files.read_file(path)) end
			return read_bytes and buffer:text(0, read_bytes) or nil
		end
		local programs = processes({ event_loop = event_loop, machine = { processes = kernel_info.list_process_ids, process = kernel_info.read_process }, read_file = read_short_file, watch = watcher.create_watcher({ c = c, memory = memory, socket_event_loop = dependencies.socket_event_loop }).watch_process,
			signal = signals(c), user_id = nil, ancestor_pid = nil })
		local loaded_user_names = nil --: is(loaded_user_names, Optional(Map(Number, String)))
		return process_rows({ event_loop = event_loop, numbers = kernel_info.list_process_ids, read_file = read_short_file, program = programs.one, find_process_application = find_process_application, interval_ms = get_interval_ms, user_name = function(user_id)
			local user_names = loaded_user_names
			if not user_names then
				user_names = {}
				for user_name, user_id_text in (files.read_file("/etc/passwd") or ""):gmatch("([^:\n]+):[^:\n]*:(%d+):") do user_names[tonumber(user_id_text) or -1] = user_name end
				loaded_user_names = user_names
			end
			return user_names[user_id]
		end })
	end
end

return M
