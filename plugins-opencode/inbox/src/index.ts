import { Plugin } from "@opencode/plugin"
import fs from "node:fs"
import {
	readSnapshot,
	runTriage,
	inboxCliPath,
	inboxStateDir,
	answerFeedback,
	buildPassPrompt,
	buildReconsiderPrompt,
	type PassKind,
	type TriageAction,
	type Snapshot,
} from "./core.js"
import { Inbox } from "./rpc.js"

const HINT_KEY = "agent-toolkit-inbox"
const WATCH_DEBOUNCE_MS = 200

// The four interactive passes, same as the Claude plugin: triage walks all
// three kinds, the others one each. Each starts with the reconsider step
// (buildPassPrompt); inbox:reconsider is registered separately below.
const PASSES: Record<string, PassKind[]> = {
	"inbox:triage": ["question", "decision", "followup"],
	"inbox:questions": ["question"],
	"inbox:decisions": ["decision"],
	"inbox:followups": ["followup"],
}

export default Plugin.define({
	id: "agent-toolkit.inbox",
	async setup(ctx) {
		const cli = inboxCliPath()
		const stateDir = inboxStateDir()
		fs.mkdirSync(stateDir, { recursive: true })

		const registration = await ctx.rpc.register(Inbox, {
			snapshot: async (input) => {
				const { sessionID } = input as { sessionID: string }
				return (await readSnapshot(sessionID, cli)) as Snapshot
			},
			triage: async (input, context) => {
				const { sessionID, action, id, note, resume } = input as {
					sessionID: string
					action: TriageAction
					id: string
					note?: string
					resume?: boolean
				}
				let snap: Snapshot
				try {
					snap = await runTriage(sessionID, action, id, note, cli)
				} catch (err) {
					const message = String(err instanceof Error ? err.message : err)
					return context.error("cli_failed", message, { message })
				}
				// Feed the answer back so the parked agent learns it. Default:
				// instruction entry applied at the next step boundary (stay
				// parked). resume: true → synthetic message, continue now.
				// Best-effort: the state change already landed; a dead session
				// must not turn a successful triage into an RPC error.
				if (action === "answer" && note) {
					const text = answerFeedback(id, note)
					try {
						if (resume) await ctx.session.synthetic({ sessionID, text })
						else await ctx.session.instructions.entry.put({ sessionID, key: `${HINT_KEY}:answer:${id}`, value: text })
					} catch {
						/* session gone or not promptable; the answer is still recorded */
					}
				}
				await registration.events.emit("changed", { sessionID, counts: snap.counts })
				return snap
			},
		})

		// --- state dir watch → changed events ---------------------------------
		// The CLI is the writer (any harness); fs.watch keeps every connected
		// TUI current without polling. Debounced per session; a failed read is
		// just a missed beat — the next event or a fresh snapshot() recovers.
		const timers = new Map<string, NodeJS.Timeout>()
		const watcher = fs.watch(stateDir, (_event, filename) => {
			if (!filename || !filename.endsWith(".json")) return
			const sessionID = filename.slice(0, -".json".length)
			const existing = timers.get(sessionID)
			if (existing) clearTimeout(existing)
			timers.set(
				sessionID,
				setTimeout(async () => {
					timers.delete(sessionID)
					try {
						const snap = await readSnapshot(sessionID, cli)
						await registration.events.emit("changed", { sessionID, counts: snap.counts })
					} catch {
						/* transient write race; next event retries */
					}
				}, WATCH_DEBOUNCE_MS),
			)
		})

		// --- session hint (replaces Claude's SessionStart hook) ---------------
		// One keyed instruction entry per session: survives compaction, applies
		// at the next step boundary, costs no extra model turn. Subscribes to
		// execution.started too (not just created) so sessions that predate the
		// plugin install still learn the CLI path on their next run; the keyed
		// put is idempotent, so repeat events are free.
		const controller = new AbortController()
		void (async () => {
			try {
				for await (const event of ctx.event.subscribe({
					types: ["session.created", "session.execution.started"],
					signal: controller.signal,
				})) {
					const data = event.data as { id?: string; sessionID?: string; session?: { id?: string } }
					const sessionID = data.session?.id ?? data.id ?? data.sessionID
					if (!sessionID) continue
					await ctx.session.instructions
						.entry.put({
							sessionID,
							key: HINT_KEY,
							value:
								`Inbox tracker is active for this session. Record blockers, decisions, and followups with: ` +
								`bash ${cli} --session ${sessionID} add question|decision|followup --title T [--context C] [--option O]... ` +
								`Questions are NON-BLOCKING by default: park the question, state your assumption as a decision if needed, and keep working. ` +
								`Pass --blocking only when you genuinely cannot proceed without the user. ` +
								`Never poll or ask the user to check the inbox; the user reviews it from the sidebar/panel.`,
						})
						.catch(() => {
							/* session may already be gone */
						})
				}
			} catch {
				/* stream ended (dispose/abort) or transport error; hint seeding stops */
			}
		})()

		// --- interactive pass commands (parity with the Claude inbox skills) --
		// Command files can't resolve plugin-relative paths, so the plugin
		// registers the commands, reads the open items itself and hands the agent
		// the pass procedure (buildPassPrompt) to run with the `question` tool.
		const commandReg = await ctx.command.transform((editor) => {
			for (const [name, kinds] of Object.entries(PASSES)) {
				editor.add({
					name,
					description:
						kinds.length > 1
							? "Interactive pass over everything open in the session inbox"
							: `Interactive pass over the open ${kinds[0]}s in the session inbox`,
					execute: async ({ sessionID, prompt, delivery }) => {
						const snap = await readSnapshot(sessionID, cli)
						const text =
							buildPassPrompt(kinds, snap, sessionID, cli) ??
							"The inbox has nothing open for this pass. Tell the user so and stop."
						await ctx.session.prompt({ ...prompt, sessionID, delivery, text })
					},
				})
			}
			// Non-interactive: settle what the session already resolved, ask nothing.
			editor.add({
				name: "inbox:reconsider",
				description: "Settle inbox items the session already resolved, without asking anything",
				execute: async ({ sessionID, prompt, delivery }) => {
					const snap = await readSnapshot(sessionID, cli)
					const text =
						buildReconsiderPrompt(snap, sessionID, cli) ?? "The inbox has nothing open. Tell the user so and stop."
					await ctx.session.prompt({ ...prompt, sessionID, delivery, text })
				},
			})
		})

		return () => {
			controller.abort()
			watcher.close()
			for (const t of timers.values()) clearTimeout(t)
			timers.clear()
			void commandReg.dispose()
			void registration.dispose()
		}
	},
})
