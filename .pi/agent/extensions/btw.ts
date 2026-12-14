import { execFile } from "node:child_process";
import type { ThinkingLevel, UserMessage } from "@earendil-works/pi-ai";
import type { ExtensionAPI, ExtensionCommandContext, Theme } from "@earendil-works/pi-coding-agent";
import { buildSessionContext, convertToLlm, getMarkdownTheme } from "@earendil-works/pi-coding-agent";
import { Markdown, matchesKey, truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";

const SPINNER_FRAMES = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
const COLLAPSED_MAX_LINES = 8;

const BTW_SYSTEM_ADDENDUM = [
	"You are answering an ephemeral /btw side question from the user.",
	"This exchange is not added to the main conversation history.",
	"Answer concisely and directly using the conversation context above.",
	"You do not have tool access in /btw; if answering requires reading files or running commands not already in context, say so briefly.",
].join(" ");

interface BtwRecord {
	question: string;
	answer: string;
	error?: string;
}

function copyToClipboard(text: string): Promise<boolean> {
	const candidates: Array<[string, string[]]> =
		process.platform === "darwin"
			? [["pbcopy", []]]
			: [
					["wl-copy", []],
					["xclip", ["-selection", "clipboard"]],
					["xsel", ["--clipboard", "--input"]],
				];

	return new Promise((resolve) => {
		const tryNext = (index: number) => {
			if (index >= candidates.length) {
				resolve(false);
				return;
			}
			const [cmd, args] = candidates[index];
			const child = execFile(cmd, args, (err) => {
				if (!err) resolve(true);
				else tryNext(index + 1);
			});
			child.stdin?.end(text);
		};
		tryNext(0);
	});
}

function toReasoningLevel(level: string): ThinkingLevel | undefined {
	if (level === "minimal" || level === "low" || level === "medium" || level === "high" || level === "xhigh") {
		return level;
	}
	return undefined;
}

export default function btwExtension(pi: ExtensionAPI) {
	let lastRecord: BtwRecord | undefined;

	async function openBtwCard({
		ctx,
		question,
		existing,
	}: {
		ctx: ExtensionCommandContext;
		question: string;
		existing?: BtwRecord;
	}): Promise<void> {
		const model = ctx.model;
		if (!existing && !model) {
			ctx.ui.notify("No model selected", "error");
			return;
		}

		await ctx.ui.custom<void>((tui, theme: Theme, _kb, done) => {
			const mdTheme = getMarkdownTheme();
			const abortController = new AbortController();

			let answer = existing?.answer ?? "";
			let errorText = existing?.error ?? "";
			let streaming = !existing;
			let phase: "working" | "thinking" | "streaming" | "done" | "error" = existing
				? existing.error
					? "error"
					: "done"
				: "working";
			let expanded = false;
			let scrollOffset = 0;
			let spinnerIdx = 0;
			let copiedFlash = false;
			let lastRenderedBodyLines = 0;
			let lastViewportHeight = COLLAPSED_MAX_LINES;

			const spinnerTimer = streaming
				? setInterval(() => {
						spinnerIdx = (spinnerIdx + 1) % SPINNER_FRAMES.length;
						tui.requestRender();
					}, 80)
				: undefined;

			let copiedTimer: ReturnType<typeof setTimeout> | undefined;

			const cleanup = () => {
				if (spinnerTimer) clearInterval(spinnerTimer);
				if (copiedTimer) clearTimeout(copiedTimer);
			};

			const close = () => {
				if (streaming) abortController.abort();
				cleanup();
				done(undefined);
			};

			if (!existing && model) {
				const sessionCtx = buildSessionContext(ctx.sessionManager.getEntries(), ctx.sessionManager.getLeafId());
				const history = convertToLlm(sessionCtx.messages);
				const userMessage: UserMessage = {
					role: "user",
					content: [{ type: "text", text: question }],
					timestamp: Date.now(),
				};
				const baseSystem = ctx.getSystemPrompt();
				const systemPrompt = baseSystem ? `${baseSystem}\n\n${BTW_SYSTEM_ADDENDUM}` : BTW_SYSTEM_ADDENDUM;
				const reasoning = toReasoningLevel(pi.getThinkingLevel());

				(async () => {
					try {
						const stream = ctx.modelRegistry.streamSimple(
							model,
							{ systemPrompt, messages: [...history, userMessage] },
							{ reasoning, signal: abortController.signal },
						);

						for await (const event of stream) {
							if (abortController.signal.aborted) return;
							if (event.type === "thinking_delta" && !answer) {
								phase = "thinking";
								tui.requestRender();
							} else if (event.type === "text_delta") {
								phase = "streaming";
								answer += event.delta;
								tui.requestRender();
							} else if (event.type === "error") {
								errorText = event.error.errorMessage || "Request failed";
								phase = "error";
							}
						}

						if (abortController.signal.aborted) return;
						const finalMsg = await stream.result();
						if (finalMsg.usage && finalMsg.usage.totalTokens > 0) {
							pi.appendUsage({
								kind: "btw",
								provider: finalMsg.provider,
								model: finalMsg.model,
								usage: finalMsg.usage,
							});
						}
						if (!answer && !errorText) {
							const textParts = finalMsg.content
								.filter((c): c is { type: "text"; text: string } => c.type === "text")
								.map((c) => c.text)
								.join("")
								.trim();
							if (textParts) answer = textParts;
							else if (finalMsg.errorMessage) errorText = finalMsg.errorMessage;
							else errorText = `Empty response (${finalMsg.stopReason})`;
						}
						phase = errorText ? "error" : "done";
						lastRecord = { question, answer, error: errorText || undefined };
					} catch (err) {
						if (abortController.signal.aborted) return;
						errorText = err instanceof Error ? err.message : String(err);
						phase = "error";
						lastRecord = { question, answer, error: errorText };
					} finally {
						streaming = false;
						if (spinnerTimer) clearInterval(spinnerTimer);
						tui.requestRender();
					}
				})();
			}

			const bar = () => theme.fg("accent", "┃");

			const prefixLine = (content: string, width: number): string => {
				const prefix = ` ${bar()} `;
				const maxContent = Math.max(1, width - visibleWidth(prefix));
				return `${prefix}${truncateToWidth(content, maxContent)}`;
			};

			return {
				render(width: number): string[] {
					const innerWidth = Math.max(20, width - 4);
					const lines: string[] = [];

					lines.push(prefixLine(`${theme.fg("accent", theme.bold("/btw"))} ${theme.fg("text", question)}`, width));
					lines.push(` ${bar()}`);

					if (streaming && !answer) {
						const frame = theme.fg("accent", SPINNER_FRAMES[spinnerIdx]);
						const label = phase === "thinking" ? "Thinking..." : "Working...";
						lines.push(prefixLine(`${frame}  ${theme.fg("muted", `${label} (Enter/Esc to cancel)`)}`, width));
						return lines;
					}

					const bodyLines: string[] = [];
					if (errorText) {
						bodyLines.push(theme.fg("error", errorText));
					} else {
						const md = new Markdown(answer.trim() || " ", 0, 0, mdTheme);
						const rendered = md.render(innerWidth);
						for (const line of rendered) bodyLines.push(line);
					}

					lastRenderedBodyLines = bodyLines.length;
					const termRows = tui.terminal.rows || 24;
					const maxVisible = expanded ? Math.max(10, termRows - 8) : COLLAPSED_MAX_LINES;
					lastViewportHeight = maxVisible;

					const maxScroll = Math.max(0, bodyLines.length - maxVisible);
					if (scrollOffset > maxScroll) scrollOffset = maxScroll;

					const visible = bodyLines.slice(scrollOffset, scrollOffset + maxVisible);
					for (const line of visible) {
						lines.push(prefixLine(line, width));
					}

					const hiddenBelow = bodyLines.length - (scrollOffset + visible.length);
					if (hiddenBelow > 0) {
						lines.push(prefixLine(theme.fg("dim", `… ${hiddenBelow} more line${hiddenBelow === 1 ? "" : "s"}`), width));
					}

					const hints: string[] = [];
					if (streaming) {
						hints.push(`${SPINNER_FRAMES[spinnerIdx]} streaming`);
						if (bodyLines.length > COLLAPSED_MAX_LINES) hints.push(expanded ? "Tab collapse" : "Tab expand");
						hints.push("Enter/Esc cancel");
					} else {
						if (bodyLines.length > COLLAPSED_MAX_LINES) {
							hints.push(expanded ? "Tab to collapse" : "Tab to expand");
						}
						if (bodyLines.length > maxVisible) hints.push("↑/↓ scroll");
						if (answer) hints.push(copiedFlash ? theme.fg("success", "Copied!") : "c copy");
						hints.push("Enter/Esc to dismiss");
					}

					lines.push(prefixLine(theme.fg("dim", hints.join(" · ")), width));
					return lines;
				},

				invalidate() {},

				handleInput(data: string) {
					if (matchesKey(data, "escape") || matchesKey(data, "enter") || matchesKey(data, "ctrl+c")) {
						close();
						return;
					}
					if (matchesKey(data, "tab")) {
						expanded = !expanded;
						if (!expanded) scrollOffset = 0;
						tui.requestRender();
						return;
					}
					if (matchesKey(data, "up") || data === "k") {
						if (scrollOffset > 0) {
							scrollOffset -= 1;
							tui.requestRender();
						}
						return;
					}
					if (matchesKey(data, "down") || data === "j") {
						const maxScroll = Math.max(0, lastRenderedBodyLines - lastViewportHeight);
						if (scrollOffset < maxScroll) {
							scrollOffset += 1;
							tui.requestRender();
						}
						return;
					}
					if (matchesKey(data, "pageUp")) {
						scrollOffset = Math.max(0, scrollOffset - Math.max(1, lastViewportHeight - 2));
						tui.requestRender();
						return;
					}
					if (matchesKey(data, "pageDown")) {
						const maxScroll = Math.max(0, lastRenderedBodyLines - lastViewportHeight);
						scrollOffset = Math.min(maxScroll, scrollOffset + Math.max(1, lastViewportHeight - 2));
						tui.requestRender();
						return;
					}
					if (data === "c" && answer && !streaming) {
						copyToClipboard(answer).then((ok) => {
							if (!ok) return;
							copiedFlash = true;
							tui.requestRender();
							if (copiedTimer) clearTimeout(copiedTimer);
							copiedTimer = setTimeout(() => {
								copiedFlash = false;
								tui.requestRender();
							}, 1500);
						});
					}
				},
			};
		});
	}

	pi.registerCommand("btw", {
		description: "Ask an ephemeral side question using current conversation context",
		handler: async (args, ctx) => {
			const trimmed = args.trim();
			if (!trimmed) {
				if (lastRecord && ctx.mode === "tui") {
					await openBtwCard({ ctx, question: lastRecord.question, existing: lastRecord });
				} else {
					ctx.ui.notify("Usage: /btw <question> (or /btw copy)", "info");
				}
				return;
			}

			if (trimmed === "copy") {
				if (!lastRecord?.answer) {
					ctx.ui.notify("No /btw answer to copy yet", "info");
					return;
				}
				const ok = await copyToClipboard(lastRecord.answer);
				ctx.ui.notify(ok ? "Copied last /btw answer to clipboard" : "Failed to copy to clipboard", ok ? "info" : "error");
				return;
			}

			if (ctx.mode !== "tui") {
				ctx.ui.notify("/btw requires interactive TUI mode", "error");
				return;
			}

			await openBtwCard({ ctx, question: trimmed });
		},
	});
}
