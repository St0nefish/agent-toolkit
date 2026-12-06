// test-inbox-core.mjs — unit tests for the harness-free inbox core module
// (snapshot parsing, counts, blocking, triage round-trips against the real
// vendored CLI with a sandboxed state dir). Run via test-inbox-core.sh.
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import fs from "node:fs"
import os from "node:os"
import path from "node:path"

const repo = path.resolve(import.meta.dirname, "../..")
const CLI = path.join(repo, "plugins-opencode/inbox/scripts/inbox")

const TMP = fs.mkdtempSync(path.join(os.tmpdir(), "inbox-core-"))
process.env.INBOX_STATE_DIR = path.join(TMP, "state")

const core = await import(path.join(repo, "plugins-opencode/inbox/src/core.ts"))

let pass = 0
let fail = 0
const t = async (label, fn) => {
	try {
		await fn()
		console.log(`  \x1b[32m✓\x1b[0m ${label}`)
		pass++
	} catch (err) {
		console.log(`  \x1b[31m✗\x1b[0m ${label}  (${err.message})`)
		fail++
	}
}

const cli = (...args) => execFileSync("bash", [CLI, ...args], { encoding: "utf8" })

await t("inboxStateDir honors INBOX_STATE_DIR", () => {
	assert.equal(core.inboxStateDir(), process.env.INBOX_STATE_DIR)
})

await t("inboxCliPath resolves inside the plugin", () => {
	assert.ok(fs.existsSync(core.inboxCliPath()), core.inboxCliPath())
})

await t("empty session snapshot is all zeros", async () => {
	const snap = await core.readSnapshot("core-empty")
	assert.deepEqual(snap.counts, { questions: 0, decisions: 0, followups: 0, blocking: 0 })
})

cli("--session", "core-mixed", "add", "question", "--title", "Plain?")
cli("--session", "core-mixed", "add", "question", "--blocking", "--title", "Hard stop?")
cli("--session", "core-mixed", "add", "decision", "--title", "Chose X", "--chosen", "X")
cli("--session", "core-mixed", "add", "followup", "--title", "Add docs")

await t("counts reflect all kinds and blocking", async () => {
	const snap = await core.readSnapshot("core-mixed")
	assert.deepEqual(snap.counts, { questions: 2, decisions: 1, followups: 1, blocking: 1 })
})

await t("items carry titles and blocking flags", async () => {
	const snap = await core.readSnapshot("core-mixed")
	assert.equal(snap.items.questions[1].blocking, true)
	assert.equal(snap.items.questions[0].blocking, false)
	assert.equal(snap.items.questions[1].title, "Hard stop?")
})

await t("countsOf computes from items", () => {
	const c = core.countsOf({
		questions: [{ id: 1, title: "a", blocking: true }, { id: 2, title: "b" }],
		decisions: [],
		followups: [{ id: 1, title: "f" }],
	})
	assert.deepEqual(c, { questions: 2, decisions: 0, followups: 1, blocking: 1 })
})

await t("runTriage answer removes the question and returns fresh snapshot", async () => {
	const snap = await core.runTriage("core-mixed", "answer", "Q1")
	assert.equal(snap.counts.questions, 1)
	assert.equal(snap.counts.blocking, 1) // the blocking one remains
})

await t("runTriage resolve/done clear decisions/followups", async () => {
	let snap = await core.runTriage("core-mixed", "resolve", "D1")
	assert.equal(snap.counts.decisions, 0)
	snap = await core.runTriage("core-mixed", "done", "F1")
	assert.equal(snap.counts.followups, 0)
})

await t("runTriage on a missing item rejects (caller surfaces cli_failed)", async () => {
	await assert.rejects(() => core.runTriage("core-mixed", "answer", "Q99"))
})

await t("answerFeedback names the item and the note", () => {
	const text = core.answerFeedback("Q3", "use postgres")
	assert.match(text, /Q3/)
	assert.match(text, /use postgres/)
})

const passSnap = {
	counts: { questions: 1, decisions: 1, followups: 0, blocking: 0 },
	items: {
		questions: [{ id: 1, title: "Q one?" }],
		decisions: [{ id: 1, title: "D one?", chosen: "X" }],
		followups: [],
	},
}

await t("buildPassPrompt scopes to the requested kinds and skips empty ones", () => {
	const q = core.buildPassPrompt(["question"], passSnap, "s1", "/cli/inbox")
	assert.match(q, /Q one\?/)
	assert.doesNotMatch(q, /D one\?/)
	const all = core.buildPassPrompt(["question", "decision", "followup"], passSnap, "s1", "/cli/inbox")
	assert.match(all, /Q one\?/)
	assert.match(all, /D one\?/)
	assert.doesNotMatch(all, /FOLLOWUPS/)
})

await t("buildPassPrompt names the CLI record commands and the question tool", () => {
	const p = core.buildPassPrompt(["question", "decision"], passSnap, "s1", "/cli/inbox")
	assert.match(p, /bash \/cli\/inbox --session s1 answer Q<n>/)
	assert.match(p, /bash \/cli\/inbox --session s1 resolve D<n>/)
	assert.match(p, /`question` tool/)
})

await t("buildPassPrompt returns null when nothing in scope is open", () => {
	assert.equal(core.buildPassPrompt(["followup"], passSnap, "s1"), null)
})

await t("buildPassPrompt runs the reconsider step before any pass section", () => {
	const p = core.buildPassPrompt(["question", "decision"], passSnap, "s1", "/cli/inbox")
	const reconsider = p.indexOf("RECONSIDER")
	assert.ok(reconsider >= 0, "has a RECONSIDER section")
	assert.ok(reconsider < p.indexOf("QUESTIONS"), "RECONSIDER precedes QUESTIONS")
	assert.match(p, /answer Q<n> --note/)
	assert.match(p, /re-run bash \/cli\/inbox --session s1 list --kind <kind> --json/)
	assert.match(p, /Never close a question on your own reading/)
	assert.match(p, /resolve D<n> --note/)
	assert.match(p, /done F<n> --note/)
})

await t("buildReconsiderPrompt lists every open kind and asks nothing", () => {
	const p = core.buildReconsiderPrompt(passSnap, "s1", "/cli/inbox")
	assert.match(p, /Q one\?/)
	assert.match(p, /D one\?/)
	assert.match(p, /do not use the `question` tool/)
	assert.doesNotMatch(p, /QUESTIONS \(Q-numbers\)/)
})

await t("buildReconsiderPrompt returns null on an empty inbox", () => {
	const empty = { counts: core.EMPTY_COUNTS, items: { questions: [], decisions: [], followups: [] } }
	assert.equal(core.buildReconsiderPrompt(empty, "s1", "/cli/inbox"), null)
})

console.log("")
console.log(`Total: ${pass + fail}  PASS: ${pass}  FAIL: ${fail}`)
fs.rmSync(TMP, { recursive: true, force: true })
process.exit(fail === 0 ? 0 : 1)
