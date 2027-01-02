-- Loads web pages in a browser through WebDriver (https://www.w3.org/TR/webdriver2/), so they include what scripts create. Works with
-- browsers that have a driver, such as Chromium and Firefox. The browser has a new session without any data of the user's own browser.
local urls = require("net.urls")
local json = require("web.json")
local results_from_responses = require("services.results_from_responses")
local page = require("pages.page")
local page_content = require("pages.page_content")
local results = require("results")
local schema = require("net.json_schema")
local services = require("net.service")
local webdriver = require("services.webdriver")
local xml = require("net.xml")

local M = {}

-- connection: for services.webdriver. parse_html: from pages.html.create_xml_tree_parser.
-- capabilities: which browser to start, and its settings, as in the WebDriver standard.
-- stable_ms: how long a page has to stay unchanged before it's read. A page that keeps changing is read after ten times as long.
--: WebDriverPageLoaderOptions = { event_loop = results.EventLoop, connection = services.Connection, parse_html = Function({ String }, { xml.XmlElement }), capabilities = json.Json, stable_ms = Number }
--: local Running = results.Operation
--: local PageCallback = results.ResultCallback(page.Page)
-- The browser has one window, so operations run one after the other. A form is submitted on its page. If the window shows another page by
-- then, the form's page is loaded again, and what was entered there before is lost.
-- close_browser(callback): ends the session, which closes the browser. The next load_page starts a new one.
--: WebDriverPageLoader = { load_page = results.ReadOnly(Function({ String, PageCallback }, { Running })), close_browser = Function({ results.ResultCallback(results.NoValue) }, { Running }) }
--: extends(WebDriverPageLoader, page.PageLoader)
--: OnError = Function({ results.ErrorResult }, {})
--: extends(results.ResultCallback(T), OnError)

-- Fills in the form as a user does, so that scripts of the page get the events, and clicks the submit button.
-- arguments: the number of the form, and { { name, value } }. Returns an error message, or "".
local SUBMIT_FORM_SCRIPT = [[
const [form_number, entries] = arguments, form = document.querySelectorAll("form")[form_number - 1]
if (!form) return "the form no longer exists"
const values_by_name = new Map()
for (const [name, value] of entries) values_by_name.set(name, [...(values_by_name.get(name) || []), value])
for (const control of form.elements) {
	if (!control.name || control.disabled || control.type == "hidden" || control.type == "file" || /^(submit|button|image|reset)$/.test(control.type)) continue
	const values = values_by_name.get(control.name) || []
	if (control.type == "checkbox" || control.type == "radio") { if (control.checked != values.includes(control.value)) control.click() }
	else if (control.tagName == "SELECT") for (const option of control.options) option.selected = values.includes(option.value)
	else {
		const element_class = control.tagName == "TEXTAREA" ? HTMLTextAreaElement : HTMLInputElement
		Object.getOwnPropertyDescriptor(element_class.prototype, "value").set.call(control, values.shift() ?? "")
	}
	control.dispatchEvent(new Event("input", { bubbles: true }))
	control.dispatchEvent(new Event("change", { bubbles: true }))
}
const button = [...form.elements].find(control => control.type == "submit" || control.type == "image")
button ? button.click() : form.requestSubmit()
return ""
]]
-- Returns the loading state, the size and the URL of the page, separated by spaces.
local PAGE_STATE_SCRIPT = "return [document.readyState, document.documentElement ? document.documentElement.outerHTML.length : 0, location.href].join(' ')"

function M.create_page_loader(options)
	--: is(options, WebDriverPageLoaderOptions)
	--: returns(WebDriverPageLoader)
	local event_loop, connection = options.event_loop, options.connection
	local current_session_id, page_number = nil, 0
	--: is(current_session_id, Optional(String))
	local queued_operations, is_busy = {}, false
	--: is(queued_operations, List(Function({}, {})))
	local function start_next()
		local next_operation = table.remove(queued_operations, 1)
		is_busy = next_operation ~= nil
		if next_operation then next_operation() end
	end
	local function run_in_turn(callback, start)
		--: is(callback, PageCallback)
		--: is(start, Function({ results.OperationSequence, PageCallback }, {}))
		--: returns(Running)
		local operation_sequence, is_finished, is_started = results.create_operation_sequence(), false, false
		local function finish(result)
			--: is(result, results.Result(page.Page))
			if is_finished then return end
			is_finished = true
			callback(result)
			start_next()
		end
		--: is(finish, PageCallback)
		queued_operations[#queued_operations + 1] = function()
			is_started = true
			if operation_sequence.is_canceled() then return finish({ discriminator = "stopped" }) end
			start(operation_sequence, finish)
		end
		if not is_busy then
			is_busy = true
			event_loop.schedule(start_next, event_loop.now_ms())
		end
		return { cancel = function()
			operation_sequence.operation.cancel()
			event_loop.schedule(function() if is_started then finish({ discriminator = "stopped" }) end end, event_loop.now_ms())
		end }
	end

	local function with_session_id(operation_sequence, on_error, on_session_id)
		--: is(operation_sequence, results.OperationSequence)
		--: is(on_error, OnError)
		--: is(on_session_id, Function({ String }, {}))
		--: returns()
		local session_id = current_session_id
		if session_id then return on_session_id(session_id) end
		operation_sequence.set_current_operation(webdriver.newSession(connection, { body = { capabilities = options.capabilities } }, function(answer, outcome)
			if not answer then return on_error(results_from_responses.error_result_from_outcome(outcome, false)) end
			current_session_id = answer.value.sessionId
			on_session_id(answer.value.sessionId)
		end))
	end
	-- is_form_submission: a lost answer then leaves it unknown whether the form was submitted. Otherwise the page is only read.
	local function run_script(operation_sequence, session_id, is_form_submission, script_text, arguments, on_error, on_result)
		--: is(operation_sequence, results.OperationSequence)
		--: is(session_id, String)
		--: is(is_form_submission, Boolean)
		--: is(script_text, String)
		--: is(arguments, List(json.Json))
		--: is(on_error, OnError)
		--: is(on_result, Function({ String }, {}))
		--: returns()
		operation_sequence.set_current_operation(webdriver.executeScript(connection, { session = session_id, body = { script = script_text, args = arguments } }, function(answer, outcome)
			if not answer then return on_error(results_from_responses.error_result_from_outcome(outcome, is_form_submission)) end
			on_result(schema.text_from_json(answer.value) or "")
		end))
	end

	local open_url, create_page
	-- Calls back with the page once it hasn't changed for stable_ms.
	local function wait_until_stable(operation_sequence, session_id, callback)
		--: is(operation_sequence, results.OperationSequence)
		--: is(session_id, String)
		--: is(callback, PageCallback)
		--: returns()
		local last_state, unchanged_since_ms, started_ms = "", event_loop.now_ms(), event_loop.now_ms()
		local function check_state()
			--: returns()
			if operation_sequence.is_canceled() then return end
			run_script(operation_sequence, session_id, false, PAGE_STATE_SCRIPT, {}, callback, function(state)
				local now_ms = event_loop.now_ms()
				if state ~= last_state then last_state, unchanged_since_ms = state, now_ms end
				if not (state:find("^complete ") and now_ms - unchanged_since_ms >= options.stable_ms) and now_ms - started_ms < 10 * options.stable_ms then return event_loop.schedule(check_state, now_ms + options.stable_ms / 5) end
				operation_sequence.set_current_operation(webdriver.getPageSource(connection, { session = session_id }, function(answer, outcome)
					if not answer then return callback(results_from_responses.error_result_from_outcome(outcome, false)) end
					local url = urls.parse_url(state:match("^%S+ %S+ (.*)$") or "")
					-- If there is no page at the URL, Chromium shows a page of its own.
					if not url or url.scheme ~= "http" and url.scheme ~= "https" then return callback(results.failed("the browser found no web page at this address")) end
					page_number = page_number + 1
					callback(results.success(create_page(answer.value, url, page_number)))
				end))
			end)
		end
		check_state()
	end
	create_page = function(content, url, own_page_number)
		--: is(content, String)
		--: is(url, urls.Url)
		--: is(own_page_number, Number)
		--: returns(page.Page)
		local extracted_content = page_content.extract_page_content(options.parse_html(content), url)
		local url_text, links, forms = urls.serialize_url(url), {}, {}
		--: is(links, List(page.Link)); is(forms, List(page.Form))
		for i, extracted_link in ipairs(extracted_content.links) do links[i] = { text = extracted_link.text, url = extracted_link.url, relation = extracted_link.relation, load_target_page = function(callback) return open_url(extracted_link.url, callback) end } end
		for i, extracted_form in ipairs(extracted_content.forms) do
			forms[i] = { name = extracted_form.name, fields = extracted_form.fields, submit_button_label = extracted_form.submit_button_label, submit = function(answers, callback)
				local entries, error_message = page_content.create_form_data(extracted_form, answers)
				if not entries then return results.deliver_later(event_loop, callback, results.failed(error_message or "")) end
				local json_entries = {}
				--: is(json_entries, List(json.Json))
				for _, entry in ipairs(entries) do if not entry.is_hidden then json_entries[#json_entries + 1] = { discriminator = "list", items = { entry.name, entry.value } } end end
				-- From then on, every error and cancellation leaves it unknown whether the form was submitted, and a retry could submit it twice.
				local can_be_submitted = false
				local function report_submission_result(result)
					--: is(result, results.Result(page.Page))
					if result.discriminator == "done" or not can_be_submitted then return callback(result) end
					callback({ discriminator = "unclear", error_message = "the form may have been submitted, but the page after it can't be read: " .. results.error_message_from_result(result) })
				end
				--: is(report_submission_result, PageCallback)
				return run_in_turn(report_submission_result, function(operation_sequence, finish)
					with_session_id(operation_sequence, finish, function(session_id)
						local function submit_form()
							can_be_submitted = true
							local function report_submission_error(error_result)
								--: is(error_result, results.ErrorResult)
								can_be_submitted = false
								finish(error_result)
							end
							--: is(report_submission_error, OnError)
							run_script(operation_sequence, session_id, true, SUBMIT_FORM_SCRIPT, { extracted_form.form_number, { discriminator = "list", items = json_entries } }, report_submission_error, function(script_error)
								if script_error ~= "" then return report_submission_error(results.failed(script_error)) end
								wait_until_stable(operation_sequence, session_id, finish)
							end)
						end
						if page_number == own_page_number then return submit_form() end
						operation_sequence.set_current_operation(webdriver.navigateTo(connection, { session = session_id, body = { url = url_text } }, function(answer, outcome) if outcome.discriminator == "answer" then submit_form() else finish(results_from_responses.error_result_from_outcome(outcome, false)) end end))
					end)
				end)
			end }
		end
		return { url = url_text, title = extracted_content.title, language = extracted_content.language, text = extracted_content.text, links = links, forms = forms, feeds = extracted_content.feeds, structured_data_items = extracted_content.structured_data_items }
	end
	open_url = function(url_text, callback)
		--: is(url_text, String)
		--: is(callback, PageCallback)
		--: returns(Running)
		return run_in_turn(callback, function(operation_sequence, finish)
			local url = urls.parse_url(url_text)
			if not url or url.scheme ~= "http" and url.scheme ~= "https" then return finish(results.failed("it isn't the address of a web page")) end
			with_session_id(operation_sequence, finish, function(session_id)
				operation_sequence.set_current_operation(webdriver.navigateTo(connection, { session = session_id, body = { url = urls.serialize_url(url) } }, function(_, outcome)
					if outcome.discriminator ~= "answer" then return finish(results_from_responses.error_result_from_outcome(outcome, false)) end
					run_script(operation_sequence, session_id, false, "return String((performance.getEntriesByType('navigation')[0] || {}).responseStatus || '')", {}, finish, function(status)
						local status_code = tonumber(status) or 200
						if status_code >= 400 then
							page_number = page_number + 1
							return finish((status_code == 503 or status_code == 429) and { discriminator = "not now", error_message = status } or results.failed(status))
						end
						wait_until_stable(operation_sequence, session_id, finish)
					end)
				end))
			end)
		end)
	end
	return { load_page = open_url, close_browser = function(callback)
		--: is(callback, results.ResultCallback(results.NoValue))
		local ended_session_id = current_session_id
		current_session_id = nil
		if not ended_session_id then return results.deliver_later(event_loop, callback, results.success_without_value) end
		return webdriver.deleteSession(connection, { session = ended_session_id }, function(_, outcome) if outcome.discriminator == "answer" then callback(results.success_without_value) else callback(results_from_responses.error_result_from_outcome(outcome, true)) end end)
	end }
end

return M
