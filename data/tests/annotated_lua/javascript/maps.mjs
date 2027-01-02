// maps.mjs <directory>: whether the source maps of what lua/annotated_lua/page.lua wrote there lead to the right places of the Lua.
import { readFileSync, readdirSync } from "node:fs";
import { SourceMap } from "node:module";
import { join } from "node:path";

const directory = process.argv[2];
const word = /^[A-Za-z_$][\w$]*/;
// What has another name in Lua, or none. A name that already means something in JavaScript has a _ or a number behind it.
const other = new Set("const let function if else for while do return throw new true false undefined typeof this of null class static export break continue String Math Map Set Error".split(" "));
// What page/lua.js gives; one of them can have a number behind it, too.
const helpers = new Set(["constructor", "mod", "compare", "take_out", "by", "fail", "pcall", "text", "instance", "put", "is_truthy_in_lua"]);
let names = 0, places = 0;

// What another name for the same stands for, see stale.lua: the last one declared before that line.
function resolve(name, js, line) {
	if (!/^(now|read)\d*$/.test(name)) return name;
	for (let at = line; at >= 0; at--) {
		const [, value] = js[at].match(new RegExp(`const ${name} = (?:\\(\\) => )?([\\w$]+)`)) ?? [];
		if (value) return value === "this" ? "self" : resolve(value, js, at - 1);
	}
	return name;
}
const wrong = [];
for (const path of readdirSync(directory, { recursive: true })) {
	if (!path.endsWith(".js.map")) continue;
	const whole = JSON.parse(readFileSync(join(directory, path), "utf8")), all = readFileSync(join(directory, path.slice(0, -4)), "utf8").split("\n");
	// What one.lua has joined has a map for each part (ECMA-426, section 9).
	for (const [at, { offset, map }] of (whole.sections ?? [{ offset: { line: 0 }, map: whole }]).entries()) check(path, map, all.slice(offset.line, whole.sections?.[at + 1]?.offset.line));
}
function check(path, map, js) {
	const lua = map.sourcesContent[0].split("\n");
	const entries = new SourceMap(map);
	const names_before = names;
	let found = 0;
	// Whether the name is declared above for the same place of the Lua, which has no name for it there (`twice` in items.lua). A function in between can
	// have one of the same name.
	function is_made(name, line, entry) {
		for (let at = line; at >= 0; at--) {
			const column = js[at].indexOf(`const ${name} = `);
			if (column < 0) continue;
			const declared = entries.findEntry(at, column);
			if (declared.generatedLine === at && declared.originalLine === entry.originalLine && declared.originalColumn === entry.originalColumn) return true;
		}
		return false;
	}
	js.forEach((text, line) => {
		let before = -1;
		for (let column = 0; column < text.length; column++) {
			const entry = entries.findEntry(line, column);
			if (entry.generatedLine !== line || entry.generatedColumn !== column || column === before) continue;
			before = column;
			places++;
			const there = lua[entry.originalLine]?.slice(entry.originalColumn);
			const name = word.exec(text.slice(column))?.[0];
			if (there === undefined || there === "") {
				wrong.push(`${path}:${line + 1}:${column + 1} leads to no text`);
			} else if (name && !other.has(name) && word.test(there)) {
				names++;
				// The place of a call, a function or a remainder is where the whole of it begins.
				const original = word.exec(there)[0], own = name.replace(/(_\d*|\d+)$/, ""), plain = resolve(name, js, line).replace(/(_\d*|\d+)$/, "");
				const words = there.split(/\W+/);
				if (original === name || original === plain) {
					found++;
				} else if (text.slice(0, column).endsWith("new ") && /^[\w.]+\(/.test(there)) {
					// A call of the function that makes one.
				} else if (words.some((one) => one !== "" && new RegExp(`\\.${one} = ${own}\\b`).test(map.sourcesContent[0]))) {
					// A local that the file also gives out under another name, M.kind = kind_of, is called by its own.
				} else if (is_made(name, line, entry)) {
					// A name that the compiler made for a value that is used twice.
				} else if (!helpers.has(own) && !words.includes(plain) && !words.includes(own)) {
					wrong.push(`${path}:${line + 1}:${column + 1} '${name}' leads to '${there.slice(0, 40)}'`);
				}
			}
		}
	});
	if (found === 0 && names > names_before) wrong.push(`${path}: no name leads to the same name`);
}
console.log(`${places} places, ${names} names, ${wrong.length} wrong`);
if (wrong.length > 0 || names === 0) { console.log(wrong.join("\n")); process.exitCode = 1; }
