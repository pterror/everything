-- Puts machine code into memory and makes it a function, for lua/vector_operations. Like raw.lua it uses the FFI, isn't
-- type-checked and makes no decisions. Whatever is handed to its functions runs with all rights of the process, so only
-- sse2_vector_operation_compiler.lua gets this.
--
-- The memory is never writable and executable at the same time: it's written while it's writable only, and then changed to
-- executable only, for good.
--
--   raw_executable_memory(ffi) -> { load_pixel_row_code, load_masked_pixel_row_code }
--   load_pixel_row_code(machine_code) -> the function in it, void (uint32_t *, const uint32_t *, int32_t), or nil if the
--     system refuses. The memory is freed when the function is no longer referenced.
--   load_masked_pixel_row_code(machine_code): the same for void (uint32_t *, const uint8_t *, int32_t, uint32_t)
return function(ffi)
	local cast, copy, gc = ffi.cast, ffi.copy, ffi.gc
	local PIXEL_ROW_FUNCTION = ffi.typeof("void (*)(uint32_t *, const uint32_t *, int32_t)")
	local MASKED_PIXEL_ROW_FUNCTION = ffi.typeof("void (*)(uint32_t *, const uint8_t *, int32_t, uint32_t)")

	local allocate, make_executable
	if ffi.os == "Windows" then
		ffi.cdef([[
			void *machine_code_VirtualAlloc(void *address, size_t size, uint32_t type, uint32_t protection) __asm__("VirtualAlloc");
			int machine_code_VirtualProtect(void *address, size_t size, uint32_t protection, uint32_t *before) __asm__("VirtualProtect");
			int machine_code_VirtualFree(void *address, size_t size, uint32_t type) __asm__("VirtualFree");
			int machine_code_FlushInstructionCache(void *process, const void *address, size_t size) __asm__("FlushInstructionCache");
			void *machine_code_GetCurrentProcess(void) __asm__("GetCurrentProcess");
		]])
		local kernel = ffi.load("kernel32")
		-- MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE, PAGE_EXECUTE_READ, MEM_RELEASE of winnt.h.
		local COMMIT_AND_RESERVE, READ_AND_WRITE, EXECUTE_AND_READ, RELEASE = 0x3000, 0x04, 0x20, 0x8000
		allocate = function(size)
			local memory = kernel.machine_code_VirtualAlloc(nil, size, COMMIT_AND_RESERVE, READ_AND_WRITE)
			if memory == nil then return nil end
			return gc(memory, function(own) kernel.machine_code_VirtualFree(own, 0, RELEASE) end)
		end
		make_executable = function(memory, size)
			if kernel.machine_code_VirtualProtect(memory, size, EXECUTE_AND_READ, ffi.new("uint32_t[1]")) == 0 then return false end
			return kernel.machine_code_FlushInstructionCache(kernel.machine_code_GetCurrentProcess(), memory, size) ~= 0
		end
	else
		ffi.cdef([[
			void *machine_code_mmap(void *address, size_t size, int protection, int flags, int fd, long offset) __asm__("mmap");
			int machine_code_mprotect(void *address, size_t size, int protection) __asm__("mprotect");
			int machine_code_munmap(void *address, size_t size) __asm__("munmap");
		]])
		local C = ffi.C
		-- PROT_READ, PROT_WRITE, PROT_EXEC and MAP_PRIVATE | MAP_ANONYMOUS of linux/mman.h.
		local READ, WRITE, EXECUTE, PRIVATE_AND_ANONYMOUS = 1, 2, 4, 0x22
		allocate = function(size)
			local memory = C.machine_code_mmap(nil, size, READ + WRITE, PRIVATE_AND_ANONYMOUS, -1, 0)
			if cast("intptr_t", memory) == -1 then return nil end
			return gc(memory, function(own) C.machine_code_munmap(own, size) end)
		end
		make_executable = function(memory, size)
			return C.machine_code_mprotect(memory, size, READ + EXECUTE) == 0
		end
	end

	local function load_executable_memory(machine_code)
		local size = #machine_code
		local memory = allocate(size)
		if not memory then return nil end
		copy(memory, machine_code, size)
		if not make_executable(memory, size) then return nil end
		return memory
	end
	local function load_pixel_row_code(machine_code)
		local memory = load_executable_memory(machine_code)
		if not memory then return nil end
		local run = cast(PIXEL_ROW_FUNCTION, memory)
		return function(destination_pixels, source_pixels, pixel_count)
			-- `memory` is an upvalue, so that the code stays as long as this function.
			if memory then run(destination_pixels, source_pixels, pixel_count) end
		end
	end

	local function load_masked_pixel_row_code(machine_code)
		local memory = load_executable_memory(machine_code)
		if not memory then return nil end
		local run = cast(MASKED_PIXEL_ROW_FUNCTION, memory)
		return function(destination_pixels, mask_bytes, pixel_count, call_parameter_word)
			if memory then run(destination_pixels, mask_bytes, pixel_count, call_parameter_word) end
		end
	end

	return { load_pixel_row_code = load_pixel_row_code, load_masked_pixel_row_code = load_masked_pixel_row_code }
end
