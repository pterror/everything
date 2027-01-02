-- Which application a process belongs to, for processes.process_rows. applications.process_application_finder finds it from desktop entries.

-- process_display_name: As in the list of running programs. process_kernel_name: At most 15 bytes of it. first_process_arguments: The program and the next two at most, enough for
--   an interpreter, its option and the script; empty for threads of the kernel. process_control_groups: The content of /proc/PID/cgroup, or "".
--: ProcessIdentity = {
--:   process_display_name = String,
--:   process_kernel_name = String,
--:   first_process_arguments = List(String),
--:   process_control_groups = String,
--: }
-- desktop file ID: The name of a desktop entry without ".desktop" (Desktop Entry Specification 1.5).
--: ParentProcessApplication = { parent_process_identity = ProcessIdentity, parent_desktop_file_id = Optional(String) }
-- Returns the desktop file ID of the application, or nil.
--: FindProcessApplication = Function({ ProcessIdentity, Optional(ParentProcessApplication) }, { Optional(String) })
--: ProcessApplicationFinderHolder = { find_process_application = FindProcessApplication }
--: is_data_type(ProcessApplicationFinderHolder)

return {}
