-- Shows a PDF file in a frame, with the browser's own viewer, for browser_client.pdf.
-- Only runs in a page.
--
--   pdf_frame(browser, make_element_document_view) -> a NewPdfFrame of browser_client.javascript_modules, or nil if the browser has no viewer
local browsers = require("web.browser")
local parts = require("browser_client.javascript_modules")

return function(browser, make_element_document_view)
	--: is(browser, browsers.Window); is(make_element_document_view, parts.MakeElementDocumentView)
	--: returns(Optional(parts.NewPdfFrame))
	if not browser.navigator.pdfViewerEnabled then return nil end
	return function(address)
		--: is(address, Function({}, { String }))
		--: returns(parts.PdfFrame)
		local element = browser.document.createElement("iframe")
		local frame = browser.HTMLIFrameElement.of(element)
		if not frame then error("the browser made no iframe", 0) end
		element.style.display, element.style.width, element.style.height, element.style.border = "block", "100%", "100%", "0"
		frame.title = "PDF"
		frame.src = address()
		-- In a shadow root, which page updates don't change. A frame that is removed and inserted again loads again, so leave it in place.
		local view = make_element_document_view(function(node)
			--: is(node, browsers.HTMLElement)
			local root = node.shadowRoot or node.attachShadow({ mode = "open" })
			if element.parentNode ~= root then root.replaceChildren(element) end
		end)
		-- Setting src would add an entry to the browser's history. The server requires revalidation, so an unchanged file isn't sent again.
		return { pdf_document_view = view, reload_pdf_file = function()
			local inside = frame.contentWindow
			if inside then inside.location.replace(browser.URL.new(address(), browser.document.baseURI).href) end
		end }
	end
end
