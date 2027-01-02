-- Formulas: what is read of TeX, MathML and Word's formulas, and that all of it is laid out and drawn, also with a font that has no table for formulas.
local handed = require("pdog_tests.handed")
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)
local display = require("draw.display_list")
local fonts = require("text.fonts")
local formulas = require("pages.formulas")
local laid_out = require("pages.formulas.formula_layout")
local layouts = require("text.layout")
local letters = require("pages.formulas.mathematical_alphanumerics")
local raster = require("draw.raster")
local trees = require("pages.dom_tree")
local utf8 = require("unicode.utf8")

--: extends(fonts.FontList, layouts.LayoutFonts)

local M = {}
local eq = support.eq

local TEX = {
	"x", "x+y=z", "a-b\\times c", "-a+(-b)", "x^2", "x_i", "x_i^2", "x'", "f''(x)", "x^{y^{z^w}}", "\\frac{a}{b}", "\\frac{a+b}{c-d}", "\\dfrac{1}{2}+\\tfrac{1}{2}", "\\frac{1}{1+\\frac{1}{1+\\frac{1}{x}}}", "\\binom{n}{k}",
	"\\sqrt{x}", "\\sqrt[3]{x+1}", "\\sqrt{\\frac{a}{b}}", "\\sqrt{\\sqrt{\\sqrt{x}}}", "\\sum_{i=1}^{n} i", "\\int_0^\\infty e^{-x^2}\\,dx", "\\prod_{p}\\frac{1}{1-p^{-s}}", "\\lim_{x\\to 0}\\frac{\\sin x}{x}", "\\max_{x\\in A} f(x)",
	"\\oint\\limits_C F", "\\left(\\frac{a}{b}\\right)^2", "\\left[\\sum_{i} x_i\\right]", "\\left\\{\\frac{\\frac{a}{b}}{\\frac{c}{d}}\\right\\}", "\\left.\\frac{df}{dx}\\right|_{x=0}", "\\left\\langle a\\middle|b\\right\\rangle",
	"\\bigl(\\Bigl(\\biggl(\\Biggl(x\\Biggr)\\biggr)\\Bigr)\\bigr)", "|x|", "\\|x\\|", "\\hat{x}+\\bar{y}+\\tilde z+\\vec{v}+\\dot a+\\ddot b", "\\widehat{abc}", "\\overline{a+b}", "\\underline{a+b}", "\\overbrace{a+b+c}^{n}", "\\underbrace{a+b+c}_{n}",
	"\\overrightarrow{AB}", "\\begin{matrix}a&b\\\\c&d\\end{matrix}", "\\begin{pmatrix}1&0\\\\0&1\\end{pmatrix}", "\\begin{vmatrix}a&b\\\\c&d\\end{vmatrix}", "f(x)=\\begin{cases}1&\\text{if }x>0\\\\0&\\text{otherwise}\\end{cases}",
	"\\begin{aligned}a&=b+c\\\\&=d\\end{aligned}", "\\begin{array}{l|r}a&b\\\\\\hline ccc&ddd\\end{array}", "\\begin{gathered}a\\\\b+c\\end{gathered}", "\\mathbb{R}^n\\to\\mathcal{L}", "\\mathbf{x}\\cdot\\mathfrak{g}", "\\mathrm{d}x", "\\mathsf{ab}\\mathtt{cd}",
	"\\operatorname{foo}(x)", "\\alpha\\beta\\Gamma\\Delta", "a\\quad b\\,c\\;d", "\\text{if and only if}", "A\\xrightarrow[below]{above}B", "\\overset{!}{=}", "\\underset{x}{y}", "a\\equiv b\\pmod{n}", "\\nabla\\times\\mathbf{E}=-\\frac{\\partial\\mathbf{B}}{\\partial t}",
	"\\iint_D f\\,dA", "\\bigcup_{i\\in I}A_i\\subseteq B", "\\sum_{\\substack{i<n\\\\j<m}}a_{ij}", "x\\mapsto x^2, y", "3.14 \\cdot 10^{-3}", "\\neg p\\lor q\\Rightarrow r", "\\left\\lfloor\\frac{x}{2}\\right\\rfloor", "\\boxed{E=mc^2}",
	"\\overrightarrow{ABCDEFG}", "x\\xRightarrow{defghij}y", "\\widetilde{abcd}", "\\int_0^1\\!\\!f",
	"\\begin{pmatrix}a\\\\b\\\\c\\\\d\\\\e\\\\f\\\\g\\\\h\\end{pmatrix}", "\\sqrt{\\begin{matrix}a\\\\b\\\\c\\\\d\\\\e\\\\f\\end{matrix}}", "\\phantom{x}y\\vphantom{\\frac{a}{b}}", "a \\over b", "{}_a^b X", "\\scriptstyle a+b", "\\smallmatrix",
}
TEX[#TEX] = "\\begin{smallmatrix}a&b\\\\c&d\\end{smallmatrix}"

-- What TeX doesn't make.
local MATHML = {
	"<math><mmultiscripts><mi>X</mi><mi>a</mi><mi>b</mi><mprescripts/><mi>c</mi><mi>d</mi></mmultiscripts></math>", "<math><mpadded width='3em' height='1em' depth='0.5em' lspace='0.3em' voffset='0.2em'><mi>x</mi></mpadded><mi>y</mi></math>",
	"<math><mfrac linethickness='5px'><mi>a</mi><mi>b</mi></mfrac></math>", "<math><mrow><mo>(</mo><mfrac><mi>a</mi><mi>b</mi></mfrac><mo>)</mo></mrow></math>", "<math><mstyle scriptlevel='2'><mi>x</mi></mstyle><mi mathsize='150%'>y</mi></math>",
	"<math><msup><mi>a</mi></msup><mi>b</mi></math>", "<math><merror><mi>x</mi></merror></math>", "<math><mrow><mo>+</mo><mn>1</mn></mrow><mo>=</mo><mover><mo>=</mo><mi>d</mi></mover><mi>x</mi></math>",
	"<math><munder><mo>→</mo><mrow><mi>a</mi><mi>b</mi><mi>c</mi><mi>d</mi></mrow></munder></math>", "<math><mrow><mo stretchy='true'>↑</mo><mfrac><mi>a</mi><mfrac><mi>a</mi><mi>b</mi></mfrac></mfrac></mrow></math>",
	"<math><mtable columnalign='left right'><mtr><mtd><mi>a</mi></mtd><mtd><mi>b</mi></mtd></mtr></mtable></math>", "<math><mi>sin</mi><mspace width='1em' height='1em' depth='1em'/><ms>s</ms></math>",
	"<math><semantics><mi>x</mi><annotation>no</annotation></semantics></math>", "<math><mo lspace='1em' rspace='50%'>+</mo><mi>x</mi></math>",
}

local function escaped(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("[&<\"]", { ["&"] = "&amp;", ["<"] = "&lt;", ["\""] = "&quot;" }))
end
-- A slanted letter is written as such: Chromium draws "f" as 𝑓, but takes the height and depth of the upright one for it.
local function written(node)
	--: is(node, trees.Node)
	--: returns(String)
	if node.discriminator == "text" then
		local parent, text = node.parent, node.text
		local cps = utf8.decode_lossy(text)
		local only = #cps == 1 and cps[1]
		if parent and parent.name == "mi" and only and not parent.attributes.mathvariant then text = utf8.encode_code_point(letters.get_styled_code_point(only, "italic")) end
		return escaped(text)
	end
	local out, names = { "<", node.name }, {}
	for name in pairs(node.attributes) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do out[#out + 1] = (' %s="%s"'):format(name, escaped(node.attributes[name] or "")) end
	out[#out + 1] = ">"
	for _, one in ipairs(node.child_nodes) do out[#out + 1] = written(one) end
	out[#out + 1] = "</" .. node.name .. ">"
	return table.concat(out)
end

local function fonts_of(path)
	local all = support.fonts()
	local list = all.create_font_list({ assert((all.load_face(path))) })
	return function() return list end
end

local function picture_of(laid, w, h, x, y)
	--: is(laid, laid_out.FormulaLayout)
	--: returns(raster.Surface, display.DisplayList)
	local surface, list = raster.create_surface(support.memory, w, h, support.pixel_row_blender), display.new()
	list:fill(0, 0, w, h, 0xFFFFFFFF)
	laid.draw(list, x, y, 0xFF000000)
	return surface, list
end

-- Our fonts of the interface have no MATH table.
local function plain_fonts() return fonts_of(support.BUNDLED) end
local function reads(source, notation)
	local element, why = formulas.parse_formula(source, notation, true)
	return element and written(element) or "not read: " .. (why or "")
end

function M.what_is_not_known_is_not_read()
	for _, source in ipairs({ "\\foo", "a+\\begin{foo}b\\end{foo}", "\\color{red}x", "\\newcommand{\\a}{b}", "\\frac{a}", "{a", "a}", "x^2^3", "x_1_2", "\\left(a", "\\right)", "\\sqrt[3",
		"\\begin{matrix}a", "a & b", "$x$", "#1", ("{"):rep(5000), ("x^{"):rep(5000) }) do
		assert(reads(source, "TeX"):find("^not read: "), source:sub(1, 40))
	end
	assert((reads("<p>x</p>", "MathML"):find("^not read: ")))
	assert((reads("<math>" .. ("<mrow>"):rep(5000), "MathML"):find("^not read: ")))
end

function M.tex_becomes_mathml()
	local function inside(source) return (reads(source, "TeX"):match("^<math display=\"block\"><semantics><mrow>(.*)</mrow><annotation encoding=\"application/x%-tex\">")) end
	eq(inside("\\frac{a}{2}"), "<mfrac><mi>𝑎</mi><mn>2</mn></mfrac>")
	eq(inside(""), "")
	assert((reads("a<b", "TeX"):find("<annotation encoding=\"application/x-tex\">a&lt;b</annotation>", 1, true)))
end

function M.what_is_not_laid_out_is_named()
	local function outside(source, notation)
		local out = {}
		for i, one in ipairs(formulas.find_unsupported_features(assert((formulas.parse_formula(source, notation))))) do out[i] = one.description end
		table.sort(out)
		return table.concat(out, ", ")
	end
	eq(outside("<math><mfenced><mi>x</mi></mfenced></math>", "MathML"), "<mfenced> in a formula")
	eq(outside("<math dir=rtl display=foo><mi class=a onclick=x mathvariant=zz style='color: red'>x</mi></math>", "MathML"), "<math dir=\"rtl\">, <math display=\"foo\">, <mi mathvariant=\"zz\">, <mi onclick=\"x\">, <mi style=\"color: red\">")
	eq(outside("<math><mtable><mtr><mtd rowspan=2><mi>a</mi></mtd></mtr></mtable></math>", "MathML"), "<mtd rowspan=\"2\">")
	-- What this makes itself is all laid out.
	for _, source in ipairs(TEX) do eq(outside(source, "TeX"), "", source) end
	for _, source in ipairs(MATHML) do eq(outside(source, "MathML"), "", source) end
end

function M.words_for_those_who_do_not_see_it()
	local options = { get_fonts = plain_fonts(), font_size_px = 20 } --: is(options, laid_out.Options)
	eq(formulas.layout_formula(assert((formulas.parse_formula("\\frac{a}{b}", "TeX"))), options).text, "\\frac{a}{b}")
	eq(formulas.layout_formula(assert((formulas.parse_formula("<math alttext='a over b'><mfrac><mi>a</mi><mi>b</mi></mfrac></math>", "MathML"))), options).text, "a over b")
	eq(formulas.layout_formula(assert((formulas.parse_formula("<math><mi>x</mi><mo>=</mo><msqrt><mn>2</mn></msqrt></math>", "MathML"))), options).text, "x = 2")
end

function M.a_font_without_a_table_for_formulas()
	local fonts = plain_fonts()
	local function laid(source) return formulas.layout_formula(assert((formulas.parse_formula(source, "TeX", true))), { get_fonts = fonts, font_size_px = 20 }) end
	for _, source in ipairs(TEX) do
		local one = laid(source)
		assert(one.width > 0 and one.ascent + one.descent > 0 and one.width < 1000 and one.ascent + one.descent < 1000, source)
		local surface, list = picture_of(one, math.ceil(one.width) + 4, math.ceil(one.ascent + one.descent) + 4, 2, 2 + math.ceil(one.ascent))
		raster.fill_rectangle(surface, 0, 0, surface.width, surface.height, 0xFFFFFFFF)
		list:draw_on_surface(surface, 0, 0, 1, support.glyphs())
		local dark = 0
		for i = 0, surface.stride * surface.height - 1 do if surface.pixels:get(i) % 256 < 128 then dark = dark + 1 end end
		assert(dark > 0, "nothing is drawn of " .. source)
	end
	local low, high = laid("\\left(x\\right)"), laid("\\left(\\frac{\\frac{a}{b}}{\\frac{c}{d}}\\right)")
	local function fence(one)
		--: is(one, laid_out.FormulaLayout)
		--: returns(Number)
		for _, place in ipairs(one.element_boxes) do if place.element.name == "mo" then return place.ascent + place.descent end end
		error("no fence", 0)
	end
	assert(fence(high) > 2 * fence(low), "the fence doesn't grow")
end

function M.formulas_of_word()
	local function read(inside) return reads("<m:oMath xmlns:m='http://schemas.openxmlformats.org/officeDocument/2006/math'>" .. inside .. "</m:oMath>", "Office") end
	local function math(inside) return "<math display=\"block\"><mrow>" .. inside .. "</mrow></math>" end
	local function run(text) return "<m:r><m:t>" .. text .. "</m:t></m:r>" end
	eq(read("<m:f><m:num>" .. run("a") .. "</m:num><m:den>" .. run("2") .. "</m:den></m:f>"), math("<mfrac><mi>𝑎</mi><mn>2</mn></mfrac>"))
	eq(read("<m:sSup><m:e>" .. run("x") .. "</m:e><m:sup>" .. run("2") .. "</m:sup></m:sSup>"), math("<msup><mi>𝑥</mi><mn>2</mn></msup>"))
	eq(read("<m:rad><m:radPr><m:degHide m:val='1'/></m:radPr><m:deg/><m:e>" .. run("x") .. "</m:e></m:rad>"), math("<msqrt><mi>𝑥</mi></msqrt>"))
	local limits = "<m:sub>" .. run("0") .. "</m:sub><m:sup>" .. run("n") .. "</m:sup><m:e>" .. run("i") .. "</m:e></m:nary>"
	eq(read("<m:nary><m:naryPr><m:chr m:val='∑'/></m:naryPr>" .. limits), math("<mrow><munderover><mo movablelimits=\"false\">∑</mo><mn>0</mn><mi>𝑛</mi></munderover><mi>𝑖</mi></mrow>"))
	eq(read("<m:nary>" .. limits), math("<mrow><msubsup><mo>∫</mo><mn>0</mn><mi>𝑛</mi></msubsup><mi>𝑖</mi></mrow>"))
	assert((read("<m:foo/>"):find("^not read: ")))
end

return M
