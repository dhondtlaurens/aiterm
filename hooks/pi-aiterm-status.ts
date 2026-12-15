// AiTerm PI extension schema: 10
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

import { request } from "node:http";
import { lstatSync } from "node:fs";
import { dirname } from "node:path";

// PiDriver supplies the per-user endpoint as a JSON string, never a network address.
const socketPath: string = __AITERM_HOOK_SOCKET__;
// true in a per-session -e bundle, false in the global ~/.pi/agent/extensions/ install.
const isSessionBundle: boolean = __AITERM_SESSION_BUNDLE__;

function checkEndpoint() {
    const uid = process.getuid?.();
    const root = lstatSync(dirname(dirname(socketPath)));
    const parent = lstatSync(dirname(socketPath));
    const socket = lstatSync(socketPath);
    if (!socketPath.startsWith("/") || uid === undefined || !root.isDirectory() || root.uid !== uid || (root.mode & 0o022)
        || !parent.isDirectory() || parent.uid !== uid || (parent.mode & 0o077)
        || !socket.isSocket() || socket.uid !== uid || (socket.mode & 0o077)) throw new Error("Unsafe helper endpoint");
}

// PI may wait on what a handler returns, and reporting must never hold PI up: a daemon that accepts
// the connection and stalls would cost every turn the request's whole timeout. Handlers hand back
// nothing, except under the driver test, which has to see the acknowledgement before PI exits.
const settle = (posted: Promise<void>) => process.env.AITERM_INTEGRATION_TEST ? posted : undefined;

// Posts leave one at a time, in the order PI raised them. Each is its own request, so sent at once
// they could reach the daemon out of order -- an Escape right after a turn starts would land its
// `agent_settled` before that `turn_start`, and leave the row spinning. A post that fails or times
// out still lets the next one go.
let queue: Promise<void> = Promise.resolve();

function report(event: string, ctx: ExtensionContext, overrides: Record<string, unknown> = {}): Promise<void> {
	let body: Record<string, unknown>;
	try {
		// A session another extension runs inside this process (a subagent, say) loads this extension
		// too, with this tab's ITERM_SESSION_ID. It has no UI; only the session the user drives reports.
		if (!ctx.hasUI) return Promise.resolve();
		// Read now, while PI raises the event: by the time the post leaves, the ctx may have moved on.
		const usage = ctx.getContextUsage();
		const testId = process.env.AITERM_INTEGRATION_TEST;
		body = {
			hook_event_name: event,
			session_id: ctx.sessionManager.getSessionId(),
			cwd: ctx.cwd,
			model: ctx.model ? `${ctx.model.provider}/${ctx.model.id}` : null,
			reasoning: ctx.thinkingLevel ?? null,
			context_percent: usage?.percent ?? null,
			...(testId ? { _aiterm_test_id: testId } : {}),
			...overrides,
		};
	} catch {
		// A ctx PI has invalidated throws from every getter.
		return Promise.resolve();
	}
	const posted = queue.then(() => post(body));
	queue = posted;
	return posted;
}

async function post(body: Record<string, unknown>) {
    try {
        checkEndpoint();
        const bytes = JSON.stringify(body);
        const response = await new Promise<string>((resolve, reject) => {
            let answer = "";
            const req = request({
                socketPath, path: "/hook/pi", method: "POST", agent: false,
                headers: {
                    "Content-Type": "application/json", "Content-Length": Buffer.byteLength(bytes), "X-AiTerm-Hook": "1",
                    ...(process.env.ITERM_SESSION_ID ? { "X-AiTerm-iTerm-Session": process.env.ITERM_SESSION_ID } : {}),
                },
            }, (res) => {
                res.setEncoding("utf8");
                res.on("data", (chunk: string) => {
                    answer += chunk;
                    if (answer.length > 1048576) req.destroy(new Error("Helper response too large"));
                });
                res.on("error", reject);
                res.on("end", () => {
                    if (res.statusCode === 200) resolve(answer);
                    else reject(new Error("Helper refused the request"));
                });
            });
            const timer = setTimeout(() => req.destroy(new Error("Helper timeout")), 1500);
            req.on("error", reject);
            req.on("close", () => clearTimeout(timer));
            req.end(bytes);
        });
        const testId = body._aiterm_test_id;
        if (testId) {
            const acknowledgement = JSON.parse(response) as { ok?: boolean; testId?: string };
            if (acknowledgement.ok && acknowledgement.testId === testId) {
                process.stderr.write(`AITERM_INTEGRATION_TEST_OK=${testId}\n`);
            }
        }
    } catch {
        // Status reporting must never interrupt PI, including when the endpoint cannot be verified.
    }
}

export default function (pi: ExtensionAPI) {
	// A global install yields to AiTerm's per-session -e copy in AiTerm-launched tabs (including across /reload).
	if (!isSessionBundle && process.env.AITERM_SESSION_BUNDLE === "1") return;
	// What started the run under way, on every post that says it works: the tab may not be placed yet when the run's first
	// one leaves. A prompt by its first line, or another extension's own message.
	let run: Record<string, unknown> = {};
	let runs = 0;
	pi.on("before_agent_start", (event) => {
		const { messageType, prompt } = event as { messageType?: unknown; prompt?: unknown };
		const text = typeof prompt === "string" ? prompt : "";
		const line = text.split("\n").map((each) => each.trim()).find((each) => each !== "") ?? null;
		runs += 1;
		run = {
			run_id: `${process.pid}-${Date.now()}-${runs}`,
			run_by: messageType === "custom" ? "extension" : "prompt",
			prompt: line && line.slice(0, 200),
		};
	});
	// The reason tells the daemon whether a new conversation began or the extensions merely reloaded.
	pi.on("session_start", (event, ctx) => settle(report("session_start", ctx, { reason: event.reason })));
	pi.on("agent_start", (_event, ctx) => settle(report("agent_start", ctx, run)));
	pi.on("agent_settled", (_event, ctx) => settle(report("agent_settled", ctx)));
	// Each turn of a run says the agent is at work, so a run whose `agent_start` the daemon could not
	// place -- PI starts its launch prompt before iTerm2 names the tab's job -- still shows working.
	pi.on("turn_start", (_event, ctx) => settle(report("turn_start", ctx, run)));
	pi.on("turn_end", (_event, ctx) => settle(report("turn_end", ctx)));
	pi.on("ui_prompt_start", (_event, ctx) => settle(report("ui_prompt_start", ctx)));
	pi.on("ui_prompt_end", (_event, ctx) => settle(report("ui_prompt_end", ctx)));
	// PI's Codex provider gets the ChatGPT account's limits with each response: the same quota Codex
	// spends, so they fill Codex's usage footer.
	pi.on("provider_stream_event", (event, ctx) => {
		const data = event.data as { type?: unknown; rate_limits?: unknown } | null;
		if (event.provider !== "openai-codex" || data?.type !== "codex.rate_limits" || typeof data.rate_limits !== "object" || !data.rate_limits) return;
		return settle(report("rate_limits", ctx, { vendor: "codex", rate_limits: data.rate_limits }));
	});
	pi.on("model_select", (event, ctx) => settle(report("model_select", ctx, {
		model: `${event.model.provider}/${event.model.id}`,
	})));
	pi.on("thinking_level_select", (event, ctx) => settle(report("thinking_level_select", ctx, {
		reasoning: event.level,
	})));
}
