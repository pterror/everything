// What a device goes through that comes in by a link, and what another program under the same name gets of it, for
// lua/pdog_tests/by_hand/entering_test.lua, which hands something out meanwhile:
//
//   bun data/tests/entering.js chromium|firefox BINARY DIR [NAME]
//
// NAME: under this name something stands in front of both programs, over HTTPS, as `tailscale serve` does (front.js); its address is
// then in DIR/front, and in DIR/port, which has to be there before the first link, the port that it hands on to.
// DIR/link and DIR/link2: links of the program, whose page has the title "Songs"; it waits for them. It writes DIR/end when the test is to end the
// device, and goes on when DIR/ended is there. DIR/out: what was not as it should be, a line for each; it comes last.
import fs from "node:fs";
import { launch, PATIENCE } from "../browsers/driver.js";
import { stand } from "./front.js";

const [kind, binary, dir, name] = process.argv.slice(2);
const front = name && await stand(name, () => +fs.readFileSync(dir + "/port", "utf8"));
if (front) {
	fs.writeFileSync(dir + "/front.new", `https://${name}:${front.port}`);
	fs.renameSync(dir + "/front.new", dir + "/front");
}
while (!fs.existsSync(dir + "/link2")) await Bun.sleep(20);
const wrong = [], link = fs.readFileSync(dir + "/link", "utf8"), own = new URL(link).origin;
const is = (got, want, what) => { if (got !== want) wrong.push(`${what}: ${JSON.stringify(got)} instead of ${JSON.stringify(want)}`); };

const got = [];
const other = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch(request) {
	const { pathname } = new URL(request.url);
	if (pathname !== "/favicon.ico") got.push({ pathname, cookie: request.headers.get("cookie"), referrer: request.headers.get("referer"), all: request.url + JSON.stringify([...request.headers]) });
	return new Response("<!doctype html><title>Other</title>", { headers: { "content-type": "text/html" } });
} });
const other_front = name && await stand(name, () => other.port);
const theirs = front ? `https://${name}:${other_front.port}` : `http://${new URL(link).hostname}:${other.port}`;

let browser;
try {
	browser = await launch(kind, binary, dir, 16, front && { name, pin: [front.pin, other_front.pin].join(",") });
	// Until the page says so: scripts of it can open another one.
	const until = async (expression, what) => {
		for (const end = Date.now() + PATIENCE; Date.now() < end; await Bun.sleep(30)) {
			try { if (await browser.evaluate(expression)) return; } catch {}
		}
		throw new Error(`${what}: ${await browser.evaluate("location.pathname.replace(/[0-9a-f]{32}/, 'PATH') + ' ' + document.title + ' ' + document.body?.textContent")}`);
	};
	const IN = "document.title === 'Songs' && document.readyState === 'complete'", OUT = "document.title === 'Not connected' && document.readyState === 'complete'";
	const KEPT = "localStorage.getItem('path')", PATH = "location.pathname";
	// What the live connection says first, or the reason why it ended.
	const LINE = `new Promise((done) => {
		const line = new WebSocket(Object.assign(new URL("line", location), { protocol: location.protocol.replace("http", "ws") }));
		line.onopen = () => line.send('[["hello","s1","${"a1".repeat(16)}",0,0]]');
		line.onmessage = (e) => done(e.data);
		line.onclose = (e) => done(String(e.code));
	})`;

	await browser.open(link);
	await until(IN, "comes in");
	let path = await browser.evaluate(PATH);
	is(/^\/[0-9a-f]{32}\/$/.test(path), true, "a path of its own");
	is(await browser.evaluate(KEPT), path, "it's kept");
	is(await browser.evaluate("location.hash + document.cookie"), "", "nothing of the word or the key is left");
	is(await browser.evaluate(LINE), '[["hello",0]]', "the line");

	if (front) {
		// What reached our program, by the one in front.
		is(front.seen.every((one) => one.headers.host === new URL(own).host), true, "Host as the browser has it");
		is(front.seen.filter((one) => one.headers.origin).every((one) => one.headers.origin === own), true, "Origin as the browser has it");
		is(front.seen.filter((one) => one.method === "POST").map((one) => `${one.path} ${one.version} ${one.status}`).join(), "/enter 2.0 200", "the word");
		is(front.seen.filter((one) => one.path === path + "line").map((one) => `${one.method} ${one.version} ${one.status}`).join(), "GET 1.1 101", "the line's request");
		const set = front.seen.flatMap((one) => one.cookies);
		is(set.length === 1 && set[0].endsWith("; Secure"), true, "one cookie, for encrypted connections only");
		is(await browser.evaluate("isSecureContext"), true, "a page over HTTPS");
		// One in front that says another Host than the browser: it's refused, whichever it is.
		for (const [host, status] of [["evil.example", 421], ["localhost:" + fs.readFileSync(dir + "/port", "utf8"), 403]]) {
			front.host = host;
			is(await browser.evaluate('fetch("/enter", { method: "POST", body: "' + "0".repeat(32) + '" }).then((r) => r.status)'), status, "with Host " + host);
		}
		front.host = null;
	}

	// The other program, by a link in our own page, and as any page can lead there.
	await browser.evaluate(`(location.href = ${JSON.stringify(theirs)}, true)`);
	await until("document.title === 'Other'", "goes to the other program");
	is(await browser.evaluate("document.referrer"), "", "where it came from");
	is(await browser.evaluate(KEPT + " ?? 'nothing'"), "nothing", "what is kept for the other one");
	for (const at of ["/", "/line", `/${"0f".repeat(16)}/`, `/${"0f".repeat(16)}/line`]) await browser.open(theirs + at);
	for (const one of got) {
		is(one.cookie, null, "the cookie at " + one.pathname);
		is(one.referrer, null, "the referrer at " + one.pathname);
		is(one.all.includes(path.slice(1, -1)), false, "it has the path at " + one.pathname);
	}
	is(got.length, 5, "requests to the other program");
	// So the path is a secret, and this test can see a cookie.
	await browser.open(theirs + path);
	is(/^key-songs=[0-9a-f]{64}$/.test(got.at(-1).cookie), true, "a cookie where the path is known");

	await browser.open(own + "/");
	await until(IN, "/ leads there");
	is(await browser.evaluate(PATH), path, "/ leads to its path");
	// A second link counts, too, as others can go with it than with the first.
	await browser.open(fs.readFileSync(dir + "/link2", "utf8"));
	await until(IN, "a second link");
	is(await browser.evaluate(PATH) !== path, true, "a second link leads to another path");
	is(await browser.evaluate(`fetch(${JSON.stringify(path)}).then((r) => r.status)`), 403, "the earlier path after a second link");
	path = await browser.evaluate(PATH);
	is(await browser.evaluate(KEPT), path, "that one is kept");
	await browser.evaluate("localStorage.clear()");
	await browser.open(own + "/");
	await until(OUT, "/ without what is kept");
	is(await browser.evaluate(PATH), "/", "/ without what is kept");
	await browser.open(own + path);
	await until(IN, "its path without what is kept");

	await browser.evaluate(`localStorage.setItem("path", ${JSON.stringify(path)})`);
	fs.writeFileSync(dir + "/end", "");
	while (!fs.existsSync(dir + "/ended")) await Bun.sleep(20);
	await browser.open(own + "/");
	await until(OUT + " && " + KEPT + " === null", "once it's ended");
	is(await browser.evaluate(PATH), path, "it says so where it was");
	is(await browser.evaluate(LINE), "4001", "the line once it's ended");
	await browser.open(own + "/");
	await until(OUT, "/ once it's ended");
	is(await browser.evaluate(PATH), "/", "/ once it's ended");
} catch (error) {
	wrong.push(error.message);
}
await browser?.end();
fs.writeFileSync(dir + "/out.new", wrong.join("\n"));
fs.renameSync(dir + "/out.new", dir + "/out");
process.exit(0);
