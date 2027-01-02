-- The names that the app's processes give themselves when they start (prctl(2), PR_SET_NAME): what `ps`, a task manager and the app's own list of running programs call them.
-- Without one, the kernel names each after the file that was executed, which for all of them is the loader that LuaJIT is started through ("ld-musl-x86_64."). Linux only:
-- Windows names a process after its program file.
--
--   process_names.name(role) -> the name. role: what the process is, as a path in lua/ without ".lua": the file that it starts with; for a locked process (sandboxed_process/child_start.lua) the
--     module that it works with; for a process of library_process.libraries "library_process/" and how it uses its library
--
-- Who sets it: linux.lua for the option `process_name` (the main process and the companions), sandboxed_process/child_start.lua, library_process/child_start.lua and gpu/gpu_process_start.lua.
local M = {}

-- The kernel keeps 15 bytes of a name (TASK_COMM_LEN in include/linux/sched.h is 16, with the final zero byte) and drops the rest silently.
local MOST = 15
local APP = "pdog"
-- What a helper's name has after "pdog-": at most 10 bytes.
local HELPERS = {
	["pdog/index_start"] = "idx",
	["pdog/startup/folder_server"] = "web",
	["annotated_lua/page_companion"] = "page",
	["pdog/startup/installed_software_worker"] = "apps",
	["pdog/startup/screenshot_qoi_encoding_worker"] = "qoi",
	["files/disk_worker_start"] = "disk",
	["files/save_worker_start"] = "save",
	["search/index_process_start"] = "find",
	["object_store/store_worker_start"] = "data",
	["writing/grammar_unpacking_process_start"] = "gram",
	["linux/terminal_daemon"] = "term",
	["linux/process_daemon"] = "prog",
	["video/sandboxed_video_decoder"] = "film",
	["font/sandboxed_font_reader"] = "font",
	["model_3d/sandboxed_model_reader"] = "3d",
	["pdf/sandboxed_pdf_reader"] = "pdf",
	["image/sandboxed_image_decoder"] = "pic",
	["image/sandboxed_avif_encoder"] = "enc",
	["image/sandboxed_gif_encoder"] = "enc",
	["image/sandboxed_webp_encoder"] = "enc",
	["image/conversion_process_start"] = "conv",
	["repositories/git_objects_work"] = "git",
	["svg/sandboxed_svg_renderer"] = "svg",
	["writing/sandboxed_tree_sitter"] = "code",
	["gpu/gpu_process_start"] = "gpu",
	["library_process/alsa"] = "alsa",
	["library_process/archives"] = "zip",
	["library_process/database"] = "sql",
	["library_process/gir"] = "lib",
	["library_process/headers"] = "lib",
}
--: is(HELPERS, Map(String, String))

function M.name(role)
	--: is(role, String)
	--: returns(String)
	if role == "pdog/start" then return APP end
	-- A process that isn't listed above is still recognizably the app's: the beginning of its folder's name.
	local part = HELPERS[role] or role:match("^[^/]*") or ""
	return (APP .. "-" .. part):sub(1, MOST)
end

return M
