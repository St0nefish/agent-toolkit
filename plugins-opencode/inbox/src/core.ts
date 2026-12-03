// Core inbox access: everything here is harness-free (no @opencode/plugin
// imports) so it can be unit-tested directly with node. The server part wires
// this to RPC; the TUI never touches the filesystem (it may be attached to a
// remote server) and goes through RPC instead.
import { execFile } from "node:child_process"
import { promisify } from "node:util"
import { fileURLToPath } from "node:url"
import path from "node:path"
import os from "node:os"

const exec = promisify(execFile)

// Vendored from utils/inbox by utils/sync.sh — same CLI the Claude plugin
// uses, so both harnesses share one state file and the CLI's dedupe/locking
// stays the single source of truth.
export function inboxCliPath(): string {
	return path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "scripts", "inbox")
}

export function inboxStateDir(): string {
	const xdg = process.env.XDG_STATE_HOME || path.join(os.homedir(), ".local", "state")
	return process.env.INBOX_STATE_DIR || path.join(xdg, "claude-inbox")
}

export type InboxItem = {
	id: number
	title: string
	context?: string
	options?: string[]
	recommendation?: string
	chosen?: string
	blocking?: boolean
	added?: number
	[k: string]: unknown
}

export type Counts = {
	questions: number
	decisions: number
	followups: number
	blocking: number
}

export type Snapshot = {
	counts: Counts
	items: { questions: InboxItem[]; decisions: InboxItem[]; followups: InboxItem[] }
}

export const EMPTY_COUNTS: Counts = { questions: 0, decisions: 0, followups: 0, blocking: 0 }

export function countsOf(items: Snapshot["items"]): Counts {
	return {
		questions: items.questions.length,
		decisions: items.decisions.length,
		followups: items.followups.length,
		blocking: items.questions.filter((q) => q.blocking === true).length,
	}
}

// The CLI is the state machine: dedupe, locking, and the schema all live
// there. A missing state file is an empty inbox (the CLI prints empty arrays).
export async function readSnapshot(sessionID: string, cli = inboxCliPath()): Promise<Snapshot> {
	const { stdout } = await exec("bash", [cli, "--session", sessionID, "list", "--json"])
	const parsed = JSON.parse(stdout) as Partial<Snapshot["items"]>
	const items = {
		questions: parsed.questions ?? [],
		decisions: parsed.decisions ?? [],
		followups: parsed.followups ?? [],
	}
	return { counts: countsOf(items), items }
}

export type TriageAction = "answer" | "resolve" | "done"

const TRIAGE_VERBS: Record<TriageAction, string> = { answer: "answered", resolve: "resolved", done: "completed" }

// Run a triage action through the CLI (source of truth), then re-read.
export async function runTriage(
	sessionID: string,
	action: TriageAction,
	id: string,
	note?: string,
	cli = inboxCliPath(),
): Promise<Snapshot> {
	const args = ["--session", sessionID, action, id]
	if (note) args.push("--note", note)
	await exec("bash", [cli, ...args])
	return readSnapshot(sessionID, cli)
}

// Feedback text fed back into the session after an answer, so the parked
// agent (or the next step boundary) learns the user's reply.
export function answerFeedback(id: string, note: string): string {
	return `The user answered inbox question ${id}: ${note}. Take this as settled and proceed accordingly; record any resulting choice as a decision if you deviate from the stated assumption.`
}

export { TRIAGE_VERBS }

// --- interactive passes (triage, questions, decisions, followups) -----------
// The four commands mirror the Claude skills in plugins-claude/inbox/reference/.
// OpenCode commands cannot read plugin-relative files, so the procedure text is
// carried here; keep it in step with those reference files.

export type PassKind = "question" | "decision" | "followup"

const PASS_PROCEDURES: Record<PassKind, (cli: string, sid: string) => string> = {
	question: (cli, sid) =>
		`QUESTIONS (Q-numbers). One \`question\` tool call per question, in Q order, because an answer can change the work or the next question. ` +
		`Show the title and a line or two of context. Put the recommendation first, labelled "(Recommended)", then up to 3 alternatives; free text is the "other" path. ` +
		`Act on the answer, then record it right away: bash ${cli} --session ${sid} answer Q<n>.`,
	decision: (cli, sid) =>
		`DECISIONS (D-numbers) are choices already made on a default. They are independent, so batch up to 4 per \`question\` tool call, in D order. ` +
		`Show the title, what was chosen and a line of context. First option "Approve: <chosen>" (Recommended), then the considered alternatives (up to 3). ` +
		`Approve: bash ${cli} --session ${sid} resolve D<n>. Alternative or free text: make that change to the work first, tell the user what changed, then resolve D<n>.`,
	followup: (cli, sid) =>
		`FOLLOWUPS (F-numbers) are work to consider before wrapping up. First give the user a few lines on the loose ends (uncommitted or unpushed work, open PR or worktree, background tasks). ` +
		`Followups are independent, so batch up to 4 per \`question\` tool call, in F order, with options "Do it now", "Mark done" and "Keep open". ` +
		`Do it now: do the work, then bash ${cli} --session ${sid} done F<n>. Mark done: done F<n>. Keep open or dismissed: leave it.`,
}

const PASS_ORDER: PassKind[] = ["question", "decision", "followup"]
const PASS_ITEMS: Record<PassKind, keyof Snapshot["items"]> = {
	question: "questions",
	decision: "decisions",
	followup: "followups",
}

// Prompt for an interactive pass over one kind, or all three for triage.
// Returns null when nothing in scope is open, so the command can just say so.
export function buildPassPrompt(
	kinds: PassKind[],
	snap: Snapshot,
	sessionID: string,
	cli = inboxCliPath(),
): string | null {
	const scope = PASS_ORDER.filter((k) => kinds.includes(k) && snap.items[PASS_ITEMS[k]].length > 0)
	if (scope.length === 0) return null
	const sections = scope.map(
		(k) =>
			`${PASS_PROCEDURES[k](cli, sessionID)}\nOpen items (JSON):\n${JSON.stringify(snap.items[PASS_ITEMS[k]], null, 2)}`,
	)
	return (
		`Run an interactive inbox pass with the user, using the \`question\` tool for every prompt. ` +
		`Rules: 2 to 4 options per question; if the user declines, skips or dismisses an item, leave it open and never record something they did not settle. ` +
		`When the pass is done, say how many items of each kind remain.\n\n` +
		sections.join("\n\n")
	)
}
