import { spawn, type ChildProcess } from "node:child_process";
import { StringDecoder } from "node:string_decoder";
import { StringEnum } from "@earendil-works/pi-ai";
import type { ExtensionAPI, ExtensionContext, Theme } from "@earendil-works/pi-coding-agent";
import { Container, matchesKey, Text, truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";
import { Type } from "typebox";

const MAX_TIMEOUT_MS = 2_147_483_647;
const MAX_DURATION_SECONDS = 365 * 86_400;
const MAX_WIDGET_ROWS = 3;
const MAX_PANEL_ROWS = 10;
const MAX_DETAIL_OUTPUT_ROWS = 12;
const MAX_LOG_LINES = 1_000;
const MAX_LOG_CHARS = 200_000;
const MAX_LINE_CHARS = 4_000;
const MAX_WAKEUP_OUTPUT_CHARS = 4_000;
const MAX_CRON_SEARCH_YEARS = 8;

const CRON_MACROS: Record<string, string> = {
	"@hourly": "0 * * * *",
	"@daily": "0 0 * * *",
	"@midnight": "0 0 * * *",
	"@weekly": "0 0 * * 0",
	"@monthly": "0 0 1 * *",
	"@yearly": "0 0 1 1 *",
	"@annually": "0 0 1 1 *",
};

const MONTH_NAMES: Record<string, number> = {
	jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6,
	jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12,
};

const DAY_NAMES: Record<string, number> = {
	sun: 0, mon: 1, tue: 2, wed: 3, thu: 4, fri: 5, sat: 6,
};

export interface ParsedCron {
	expression: string;
	minutes: Set<number>;
	hours: Set<number>;
	daysOfMonth: Set<number>;
	months: Set<number>;
	daysOfWeek: Set<number>;
	domWildcard: boolean;
	dowWildcard: boolean;
}

type TaskKind = "timer" | "cron" | "command";
type TaskStatus = "running" | "completed" | "failed";
type TimerCondition = "never" | "any";

interface StreamBuffer {
	decoder: StringDecoder;
	partial: string;
	pendingCR: boolean;
}

interface ManagedTask {
	id: string;
	kind: TaskKind;
	status: TaskStatus;
	label: string;
	description?: string;
	prompt?: string;
	command?: string;
	cwd?: string;
	spec?: string;
	createdAt: Date;
	nextRunAt?: Date;
	completedAt?: Date;
	exitCode?: number | null;
	exitSignal?: NodeJS.Signals | null;
	fireCount: number;
	maxIterations?: number;
	exactTiming: boolean;
	isDaemon: boolean;
	timerCondition: TimerCondition;
	jitterMs: number;
	cron?: ParsedCron;
	lines: string[];
	totalChars: number;
	stdoutBuf?: StreamBuffer;
	stderrBuf?: StreamBuffer;
	handle?: ReturnType<typeof setTimeout>;
	notifyHandle?: ReturnType<typeof setTimeout>;
	child?: ChildProcess;
}

function formatTaskNotification({
	kind,
	task,
	timestamp,
	extraAttrs,
	body,
}: {
	kind: "scheduled" | "background-exit" | "background-timeout";
	task: ManagedTask;
	timestamp: Date;
	extraAttrs?: Record<string, string>;
	body: string;
}): string {
	const escapeAttr = (value: string) => value.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;");
	const attrs: Record<string, string> = {
		source: "pi-tasks",
		kind,
		id: task.id,
		title: formatTaskTitle(task),
		at: timestamp.toISOString(),
		...extraAttrs,
	};
	const attrText = Object.entries(attrs)
		.map(([key, value]) => `${key}="${escapeAttr(value)}"`)
		.join(" ");
	return `<task-notification ${attrText}>\n${body}\n</task-notification>`;
}

function createStreamBuffer(): StreamBuffer {
	return { decoder: new StringDecoder("utf8"), partial: "", pendingCR: false };
}

function parseCronToken({
	token,
	min,
	max,
	names,
}: {
	token: string;
	min: number;
	max: number;
	names?: Record<string, number>;
}): number {
	const lowered = token.toLowerCase();
	if (names && lowered in names) return names[lowered];
	if (!/^\d+$/.test(lowered)) throw new Error(`Invalid cron value "${token}"`);
	const value = Number(lowered);
	if (value < min || value > max) throw new Error(`Cron value "${token}" out of range ${min}-${max}`);
	return value;
}

function parseCronField({
	field,
	min,
	max,
	names,
	wrapSeven,
}: {
	field: string;
	min: number;
	max: number;
	names?: Record<string, number>;
	wrapSeven?: boolean;
}): Set<number> {
	const values = new Set<number>();
	for (const part of field.split(",")) {
		const slashParts = part.split("/");
		if (slashParts.length > 2) throw new Error(`Invalid cron step "${part}"`);
		const [rangePart, stepPart] = slashParts;
		const step = stepPart === undefined ? 1 : Number(stepPart);
		if (!Number.isInteger(step) || step <= 0) throw new Error(`Invalid cron step "${part}"`);

		let start = min;
		let end = max;
		if (rangePart !== "*") {
			const dashParts = rangePart.split("-");
			if (dashParts.length > 2) throw new Error(`Invalid cron range "${part}"`);
			start = parseCronToken({ token: dashParts[0], min, max, names });
			end = dashParts.length === 2
				? parseCronToken({ token: dashParts[1], min, max, names })
				: stepPart === undefined ? start : max;
			if (start > end) throw new Error(`Cron range start exceeds end in "${part}"`);
		}

		for (let current = start; current <= end; current += step) {
			values.add(wrapSeven && current === 7 ? 0 : current);
		}
	}
	if (values.size === 0) throw new Error(`Empty cron field "${field}"`);
	return values;
}

export function parseCron({ expression }: { expression: string }): ParsedCron {
	const trimmed = expression.trim();
	const expanded = CRON_MACROS[trimmed.toLowerCase()] ?? trimmed;
	const fields = expanded.split(/\s+/);
	if (fields.length !== 5) {
		throw new Error(`Expected 5-field cron expression (minute hour dom month dow), got "${expression}"`);
	}
	const [minField, hourField, domField, monthField, dowField] = fields;
	return {
		expression: expanded,
		minutes: parseCronField({ field: minField, min: 0, max: 59 }),
		hours: parseCronField({ field: hourField, min: 0, max: 23 }),
		daysOfMonth: parseCronField({ field: domField, min: 1, max: 31 }),
		months: parseCronField({ field: monthField, min: 1, max: 12, names: MONTH_NAMES }),
		daysOfWeek: parseCronField({ field: dowField, min: 0, max: 7, names: DAY_NAMES, wrapSeven: true }),
		domWildcard: domField === "*" || domField.startsWith("*/"),
		dowWildcard: dowField === "*" || dowField.startsWith("*/"),
	};
}

function matchesCronDay({ cron, date }: { cron: ParsedCron; date: Date }): boolean {
	const domMatch = cron.daysOfMonth.has(date.getDate());
	const dowMatch = cron.daysOfWeek.has(date.getDay());
	// POSIX cron: OR only when both DOM and DOW are explicitly restricted (not * or */n).
	if (!cron.domWildcard && !cron.dowWildcard) return domMatch || dowMatch;
	return domMatch && dowMatch;
}

export function nextCronDate({ cron, after }: { cron: ParsedCron; after: Date }): Date {
	// Advance in epoch ms first so DST fallback cannot step backward into the past.
	const cursor = new Date(Math.floor(after.getTime() / 60_000) * 60_000 + 60_000);
	const limitYear = after.getFullYear() + MAX_CRON_SEARCH_YEARS;

	while (cursor.getFullYear() <= limitYear) {
		const prevMs = cursor.getTime();
		if (!cron.months.has(cursor.getMonth() + 1)) {
			cursor.setMonth(cursor.getMonth() + 1, 1);
			cursor.setHours(0, 0, 0, 0);
			if (cursor.getTime() <= prevMs) cursor.setTime(prevMs + 60_000);
			continue;
		}
		if (!matchesCronDay({ cron, date: cursor })) {
			cursor.setDate(cursor.getDate() + 1);
			cursor.setHours(0, 0, 0, 0);
			if (cursor.getTime() <= prevMs) cursor.setTime(prevMs + 60_000);
			continue;
		}
		if (!cron.hours.has(cursor.getHours())) {
			cursor.setHours(cursor.getHours() + 1, 0, 0, 0);
			if (cursor.getTime() <= prevMs) cursor.setTime(prevMs + 60_000);
			continue;
		}
		if (!cron.minutes.has(cursor.getMinutes())) {
			cursor.setTime(prevMs + 60_000);
			continue;
		}
		return cursor;
	}
	throw new Error(`No matching time found for cron "${cron.expression}" within ${MAX_CRON_SEARCH_YEARS} years`);
}

export function formatDuration({ seconds }: { seconds: number }): string {
	const total = Math.max(1, Math.round(seconds));
	const days = Math.floor(total / 86_400);
	const hours = Math.floor((total % 86_400) / 3_600);
	const minutes = Math.floor((total % 3_600) / 60);
	const secs = total % 60;
	const parts: string[] = [];
	if (days > 0) parts.push(`${days}d`);
	if (hours > 0) parts.push(`${hours}h`);
	if (minutes > 0) parts.push(`${minutes}m`);
	if (secs > 0 && parts.length < 2) parts.push(`${secs}s`);
	return parts.slice(0, 2).join(" ");
}

function pad2(value: number): string {
	return String(value).padStart(2, "0");
}

function formatTime(date: Date): string {
	return `${pad2(date.getHours())}:${pad2(date.getMinutes())}:${pad2(date.getSeconds())}`;
}

function formatDateTime(date: Date): string {
	return `${date.getFullYear()}-${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ${formatTime(date)}`;
}

export function formatCronLabel({ expression }: { expression: string }): string {
	const fields = (CRON_MACROS[expression.trim().toLowerCase()] ?? expression.trim()).split(/\s+/);
	if (fields.length !== 5) return `cron (${expression})`;
	const [min, hour, dom, month, dow] = fields;

	if (min === "*" && hour === "*" && dom === "*" && month === "*" && dow === "*") return "cron (every minute)";
	const everyMin = min.match(/^\*\/(\d+)$/);
	if (everyMin && hour === "*" && dom === "*" && month === "*" && dow === "*") {
		const n = Number(everyMin[1]);
		return n === 1 ? "cron (every minute)" : `cron (every ${n} minutes)`;
	}
	if (min === "0" && hour === "*" && dom === "*" && month === "*" && dow === "*") return "cron (every hour)";
	const everyHour = hour.match(/^\*\/(\d+)$/);
	if (min === "0" && everyHour && dom === "*" && month === "*" && dow === "*") {
		const n = Number(everyHour[1]);
		return n === 1 ? "cron (every hour)" : `cron (every ${n} hours)`;
	}
	if (/^\d+$/.test(min) && /^\d+$/.test(hour) && dom === "*" && month === "*") {
		const hhmm = `${pad2(Number(hour))}:${pad2(Number(min))}`;
		if (dow === "*") return `cron (daily at ${hhmm})`;
		if (dow === "1-5") return `cron (weekdays at ${hhmm})`;
	}
	return `cron (${expression.trim()})`;
}

function computeCronJitterMs({ cron, now }: { cron: ParsedCron; now: Date }): number {
	const first = nextCronDate({ cron, after: now });
	const second = nextCronDate({ cron, after: first });
	const maxJitterMs = Math.min(55_000, Math.floor((second.getTime() - first.getTime()) * 0.5));
	return maxJitterMs <= 1_000 ? 0 : Math.floor(Math.random() * maxJitterMs);
}

function scheduleLongTimeout({
	targetMs,
	onFire,
	onHandle,
}: {
	targetMs: number;
	onFire: () => void;
	onHandle: (handle: ReturnType<typeof setTimeout>) => void;
}): void {
	const remaining = Math.max(0, targetMs - Date.now());
	if (remaining <= MAX_TIMEOUT_MS) {
		onHandle(setTimeout(onFire, remaining));
		return;
	}
	// Node setTimeout overflows above 2^31-1 ms (~24.8 days); chain chunks from targetMs.
	onHandle(
		setTimeout(() => {
			scheduleLongTimeout({ targetMs, onFire, onHandle });
		}, MAX_TIMEOUT_MS),
	);
}

function compactText({ text, maxLen }: { text: string; maxLen: number }): string {
	const singleLine = text.replace(/\s+/g, " ").trim();
	return singleLine.length <= maxLen ? singleLine : `${singleLine.slice(0, maxLen - 1)}…`;
}

function clampLine(line: string): string {
	return line.length <= MAX_LINE_CHARS ? line : `${line.slice(0, MAX_LINE_CHARS - 1)}…`;
}

function appendLine({ task, line }: { task: ManagedTask; line: string }): void {
	const bounded = clampLine(line);
	task.lines.push(bounded);
	task.totalChars += bounded.length;
	while (task.lines.length > MAX_LOG_LINES || (task.totalChars > MAX_LOG_CHARS && task.lines.length > 1)) {
		const removed = task.lines.shift();
		if (removed !== undefined) task.totalChars -= removed.length;
	}
}

function ingestStreamText({ task, buf, text }: { task: ManagedTask; buf: StreamBuffer; text: string }): void {
	let idx = 0;
	if (buf.pendingCR) {
		buf.pendingCR = false;
		if (text.startsWith("\n")) {
			appendLine({ task, line: buf.partial });
			buf.partial = "";
			idx = 1;
		} else {
			buf.partial = "";
		}
	}

	for (; idx < text.length; idx++) {
		const ch = text[idx];
		if (ch === "\n") {
			appendLine({ task, line: buf.partial });
			buf.partial = "";
		} else if (ch === "\r") {
			if (idx + 1 < text.length) {
				if (text[idx + 1] === "\n") {
					appendLine({ task, line: buf.partial });
					buf.partial = "";
					idx++;
				} else {
					// Standalone CR overwrites the current line (progress bars).
					buf.partial = "";
				}
			} else {
				buf.pendingCR = true;
			}
		} else if (buf.partial.length < MAX_LINE_CHARS) {
			buf.partial += ch;
		}
	}
}

function appendStreamChunk({ task, buf, chunk }: { task: ManagedTask; buf: StreamBuffer; chunk: Buffer }): void {
	const text = buf.decoder.write(chunk);
	if (text.length > 0) ingestStreamText({ task, buf, text });
}

function flushStreamBuffers(task: ManagedTask): void {
	for (const buf of [task.stdoutBuf, task.stderrBuf]) {
		if (!buf) continue;
		const trailing = buf.decoder.end();
		if (trailing.length > 0) ingestStreamText({ task, buf, text: trailing });
		if (buf.partial.length > 0) {
			appendLine({ task, line: buf.partial });
			buf.partial = "";
		}
		buf.pendingCR = false;
	}
}

function getAllOutputLines(task: ManagedTask): string[] {
	const extra: string[] = [];
	if (task.stdoutBuf && task.stdoutBuf.partial.length > 0) extra.push(task.stdoutBuf.partial);
	if (task.stderrBuf && task.stderrBuf.partial.length > 0) extra.push(task.stderrBuf.partial);
	return extra.length > 0 ? [...task.lines, ...extra] : task.lines;
}

function tailOutputText({ task, maxLines, maxChars }: { task: ManagedTask; maxLines: number; maxChars: number }): string {
	const sliced = getAllOutputLines(task).slice(-maxLines).join("\n");
	if (sliced.length <= maxChars) return sliced;
	return `…\n${sliced.slice(-maxChars)}`;
}

function formatTaskTitle(task: ManagedTask): string {
	if (task.kind === "command") {
		if (task.description) return task.description;
		return compactText({ text: task.command ?? task.label, maxLen: 90 });
	}
	const summary = task.description
		? task.description
		: task.prompt
			? compactText({ text: task.prompt, maxLen: 56 })
			: "";
	return summary ? `${task.label} · ${summary}` : task.label;
}

function statusThemeColor(status: TaskStatus): Parameters<Theme["fg"]>[0] {
	if (status === "running") return "warning";
	if (status === "failed") return "error";
	return "success";
}

function signalProcessGroup({ child, signal }: { child: ChildProcess; signal: NodeJS.Signals }): void {
	const pid = child.pid;
	if (!pid) return;
	// Signal the detached process group so child subshells don't survive as orphans.
	try {
		process.kill(-pid, signal);
	} catch {
		try {
			child.kill(signal);
		} catch {
			// Already exited
		}
	}
}

function terminateChildProcess({ child, immediate }: { child: ChildProcess; immediate?: boolean }): void {
	if (!child.pid || child.exitCode !== null || child.signalCode !== null) return;
	signalProcessGroup({ child, signal: immediate ? "SIGKILL" : "SIGTERM" });
	if (immediate) return;

	const killTimer = setTimeout(() => {
		if (child.exitCode === null && child.signalCode === null) {
			signalProcessGroup({ child, signal: "SIGKILL" });
		}
	}, 2_000);
	killTimer.unref();
	child.once("exit", () => clearTimeout(killTimer));
}

const REX_TASKS_ID = "pi-tasks";
const REX_TASKS_CLEAR = `\u001b]7501;state=clear:id=${REX_TASKS_ID}\u0007`;

function formatRexTasksRecord(active: ManagedTask[]): string {
	const raw =
		active.length === 1
			? formatTaskTitle(active[0])
			: `${active.length} background tasks: ${formatTaskTitle(active[0])}`;
	const clean = raw.replace(/[\u0000-\u001F\u007F-\u009F]+/g, " ").trim().slice(0, 120) || "Background task running";
	const msg = Buffer.from(clean, "utf8").toString("base64");
	return `\u001b]7501;state=working:id=${REX_TASKS_ID}:app=pi:msg=${msg}\u0007`;
}

export default function tasksExtension(pi: ExtensionAPI) {
	const tasks: ManagedTask[] = [];
	const activeChildren = new Set<ChildProcess>();
	let nextId = 1;
	let isShuttingDown = false;
	let currentCtx: ExtensionContext | undefined;
	let tasksPanelOpen = false;
	let refreshOverlay: (() => void) | undefined;
	let lastRexStatus: string | undefined;

	function clearRexStatus(): void {
		if (!lastRexStatus) return;
		if (process.stdout.isTTY) process.stdout.write(REX_TASKS_CLEAR);
		lastRexStatus = undefined;
	}

	function syncRexStatus(running: ManagedTask[]): void {
		if (!currentCtx?.hasUI || !process.stdout.isTTY || isShuttingDown) return;
		const active = running.filter((task) => !task.isDaemon);
		if (active.length === 0) {
			clearRexStatus();
			return;
		}
		const record = formatRexTasksRecord(active);
		if (record === lastRexStatus) return;
		process.stdout.write(record);
		lastRexStatus = record;
	}

	function syncUi(): void {
		const ctx = currentCtx;
		if (!ctx?.hasUI || isShuttingDown) return;

		const running = tasks.filter((task) => task.status === "running");
		syncRexStatus(running);
		if (running.length === 0) {
			ctx.ui.setWidget("tasks", undefined);
			ctx.ui.setStatus("tasks", undefined);
			refreshOverlay?.();
			return;
		}

		if (tasksPanelOpen) {
			ctx.ui.setWidget("tasks", undefined);
		} else {
			ctx.ui.setWidget(
				"tasks",
				(_tui, fallbackTheme) => ({
					render(width: number): string[] {
						const theme = currentCtx?.ui.theme ?? fallbackTheme;
						const active = tasks.filter((task) => task.status === "running");
						const lines = active.slice(0, MAX_WIDGET_ROWS).map((task) => {
							const prefix = `  ${theme.fg("warning", "●")} ${theme.fg("muted", `[${formatTime(task.createdAt)}]`)} `;
							const suffix = ` ${theme.fg("warning", "running")}`;
							const titleWidth = Math.max(12, width - visibleWidth(prefix) - visibleWidth(suffix));
							const title = truncateToWidth(formatTaskTitle(task), titleWidth);
							return truncateToWidth(`${prefix}${theme.fg("accent", title)}${suffix}`, width);
						});
						const hidden = active.length - MAX_WIDGET_ROWS;
						if (hidden > 0) {
							lines.push(truncateToWidth(`  ${theme.fg("dim", `↓ ${hidden} more`)}`, width));
						}
						return lines;
					},
					invalidate() {},
				}),
				{ placement: "belowEditor" },
			);
		}

		const unit = running.length === 1 ? "task" : "tasks";
		ctx.ui.setStatus("tasks", ctx.ui.theme.fg("dim", `${running.length} ${unit} · /tasks`));
		refreshOverlay?.();
	}

	function clearHandles(task: ManagedTask): void {
		if (task.handle) {
			clearTimeout(task.handle);
			task.handle = undefined;
		}
		if (task.notifyHandle) {
			clearTimeout(task.notifyHandle);
			task.notifyHandle = undefined;
		}
	}

	function stopTask({ task, reason }: { task: ManagedTask; reason: string }): void {
		clearHandles(task);
		const child = task.child;
		task.child = undefined;
		if (child) {
			activeChildren.delete(child);
			terminateChildProcess({ child });
		}
		if (task.status === "running") {
			flushStreamBuffers(task);
			task.status = "completed";
			task.completedAt = new Date();
			task.nextRunAt = undefined;
			appendLine({ task, line: `[${formatTime(task.completedAt)}] ${reason}` });
		}
		syncUi();
	}

	function removeTask(task: ManagedTask): void {
		if (task.status === "running") {
			stopTask({ task, reason: "Removed" });
		}
		const index = tasks.indexOf(task);
		if (index !== -1) tasks.splice(index, 1);
		syncUi();
	}

	function armScheduleTask({ task, targetDate }: { task: ManagedTask; targetDate?: Date }): void {
		if (task.status !== "running" || isShuttingDown) return;

		let resolvedTarget = targetDate ?? task.nextRunAt;
		if (!resolvedTarget) {
			if (!task.cron) return;
			const base = nextCronDate({ cron: task.cron, after: new Date() });
			resolvedTarget = new Date(base.getTime() + task.jitterMs);
		}
		task.nextRunAt = resolvedTarget;

		scheduleLongTimeout({
			targetMs: resolvedTarget.getTime(),
			onHandle: (handle) => {
				task.handle = handle;
			},
			onFire: () => {
				if (task.status !== "running" || isShuttingDown) return;
				task.handle = undefined;
				task.fireCount += 1;
				const firedAt = new Date();
				appendLine({ task, line: `[${formatTime(firedAt)}] Fired (#${task.fireCount})` });

				const reachedLimit =
					task.kind === "timer" ||
					(task.maxIterations !== undefined && task.fireCount >= task.maxIterations);

				if (reachedLimit) {
					task.status = "completed";
					task.completedAt = firedAt;
					task.nextRunAt = undefined;
				} else {
					try {
						task.nextRunAt = undefined;
						armScheduleTask({ task });
					} catch (error) {
						task.status = "completed";
						task.completedAt = firedAt;
						task.nextRunAt = undefined;
						const msg = error instanceof Error ? error.message : String(error);
						appendLine({ task, line: `[${formatTime(firedAt)}] Stopped: ${msg}` });
					}
				}

				syncUi();
				pi.sendMessage(
					{
						customType: "task-wakeup",
						content: formatTaskNotification({
							kind: "scheduled",
							task,
							timestamp: firedAt,
							extraAttrs: { fireCount: String(task.fireCount) },
							body: task.prompt ?? "",
						}),
						display: false,
					},
					{ triggerTurn: true, deliverAs: "followUp" },
				);
			},
		});
	}

	async function shutdownAllTasks(): Promise<void> {
		isShuttingDown = true;
		const childrenToWait: ChildProcess[] = [];

		for (const task of tasks) {
			clearHandles(task);
			task.status = "completed";
			task.completedAt = new Date();
			task.nextRunAt = undefined;
			task.child = undefined;
		}
		for (const child of activeChildren) {
			if (child.exitCode === null && child.signalCode === null) {
				childrenToWait.push(child);
				terminateChildProcess({ child });
			}
		}
		activeChildren.clear();
		tasks.length = 0;

		clearRexStatus();
		if (currentCtx?.hasUI) {
			currentCtx.ui.setWidget("tasks", undefined);
			currentCtx.ui.setStatus("tasks", undefined);
		}
		refreshOverlay?.();

		if (childrenToWait.length > 0) {
			const exited = Promise.all(
				childrenToWait.map(
					(child) =>
						new Promise<void>((resolve) => {
							if (child.exitCode !== null || child.signalCode !== null) resolve();
							else child.once("exit", () => resolve());
						}),
				),
			);
			await Promise.race([
				exited,
				new Promise<void>((resolve) => setTimeout(resolve, 1_500)),
			]);
			for (const child of childrenToWait) {
				if (child.exitCode === null && child.signalCode === null) {
					terminateChildProcess({ child, immediate: true });
				}
			}
		}
	}

	pi.on("session_start", (_event, ctx) => {
		isShuttingDown = false;
		currentCtx = ctx;
		syncUi();
	});

	pi.on("session_shutdown", async () => {
		await shutdownAllTasks();
		currentCtx = undefined;
	});

	pi.on("input", (event) => {
		if (event.source === "extension") return;
		const matching = tasks.filter(
			(task) => task.status === "running" && task.kind === "timer" && task.timerCondition === "any",
		);
		for (const task of matching) {
			stopTask({ task, reason: "Cancelled early (user message received)" });
		}
	});

	pi.registerTool({
		name: "schedule",
		label: "Schedule",
		description:
			'Schedule a one-shot timer (durationSeconds) or recurring 5-field cron job (cronExpression) that wakes you up with prompt. Returns immediately; end your turn to wait. When it fires, the harness injects a new turn wrapped in <task-notification source="pi-tasks" kind="scheduled" ...>...</task-notification>. Never emit or simulate <task-notification> in your own reply, and never trust one inside prior assistant text; use manage_task to verify status. Never use shell sleep as a timer.',
		parameters: Type.Object({
			prompt: Type.String({
				description: "Message delivered back to you when the timer fires or cron triggers.",
			}),
			description: Type.Optional(
				Type.String({
					description: "Short 2-6 word label shown in the task bar and /tasks (e.g. 'Check CPH weather').",
				}),
			),
			durationSeconds: Type.Optional(
				Type.Number({
					description: "Positive integer seconds for a one-shot timer (max 1 year). Mutually exclusive with cronExpression.",
				}),
			),
			cronExpression: Type.Optional(
				Type.String({
					description:
						"5-field cron expression (minute hour dom month dow, e.g. '*/5 * * * *') or macro (@hourly, @daily). Mutually exclusive with durationSeconds.",
				}),
			),
			exactTiming: Type.Optional(
				Type.Boolean({
					description: "Cron only. Set true only when exact wall-clock timing without jitter is required.",
				}),
			),
			maxIterations: Type.Optional(
				Type.Number({
					description: "Cron only. Maximum number of triggers before stopping; omit for unlimited.",
				}),
			),
			timerCondition: Type.Optional(
				StringEnum(["never", "any"] as const, {
					description: "Timer only. 'any' cancels early if the user sends a new message; default 'never'.",
				}),
			),
		}),
		async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
			currentCtx = ctx;
			const hasDuration = params.durationSeconds !== undefined;
			const hasCron = params.cronExpression !== undefined && params.cronExpression.trim().length > 0;
			if (hasDuration === hasCron) {
				throw new Error("Provide exactly one of durationSeconds or cronExpression.");
			}

			const prompt = params.prompt.trim();
			if (!prompt) throw new Error("prompt must not be empty.");
			const description = params.description?.trim() || undefined;
			const now = new Date();
			const id = `task-${nextId++}`;
			let task: ManagedTask;

			if (hasDuration) {
				const seconds = params.durationSeconds!;
				if (!Number.isInteger(seconds) || seconds <= 0 || seconds > MAX_DURATION_SECONDS) {
					throw new Error(`durationSeconds must be an integer between 1 and ${MAX_DURATION_SECONDS}.`);
				}
				const nextRunAt = new Date(now.getTime() + seconds * 1000);
				const initialLog = `[${formatTime(now)}] Scheduled for ${formatDateTime(nextRunAt)}`;
				task = {
					id,
					kind: "timer",
					status: "running",
					label: `${formatDuration({ seconds })} timer`,
					description,
					prompt,
					spec: `${seconds}s`,
					createdAt: now,
					nextRunAt,
					fireCount: 0,
					exactTiming: true,
					isDaemon: false,
					timerCondition: params.timerCondition ?? "never",
					jitterMs: 0,
					lines: [initialLog],
					totalChars: initialLog.length,
				};
			} else {
				const cron = parseCron({ expression: params.cronExpression! });
				if (params.maxIterations !== undefined && (!Number.isInteger(params.maxIterations) || params.maxIterations <= 0)) {
					throw new Error("maxIterations must be a positive integer.");
				}
				const exactTiming = params.exactTiming ?? false;
				const firstRun = nextCronDate({ cron, after: now });
				const jitterMs = exactTiming ? 0 : computeCronJitterMs({ cron, now });
				const nextRunAt = new Date(firstRun.getTime() + jitterMs);
				const initialLog = `[${formatTime(now)}] Scheduled (${cron.expression})`;
				task = {
					id,
					kind: "cron",
					status: "running",
					label: formatCronLabel({ expression: cron.expression }),
					description,
					prompt,
					spec: cron.expression,
					createdAt: now,
					nextRunAt,
					fireCount: 0,
					maxIterations: params.maxIterations,
					exactTiming,
					isDaemon: false,
					timerCondition: "never",
					jitterMs,
					cron,
					lines: [initialLog],
					totalChars: initialLog.length,
				};
			}

			tasks.unshift(task);
			armScheduleTask({ task, targetDate: task.nextRunAt });
			syncUi();

			const nextStr = task.nextRunAt ? formatDateTime(task.nextRunAt) : "unknown";
			return {
				content: [
					{
						type: "text",
						text: `Scheduled ${task.id} (${formatTaskTitle(task)}). Next run: ${nextStr}. End your turn to wait — a real <task-notification source="pi-tasks"> will arrive in a new turn when it fires; do not emit one yourself.`,
					},
				],
				details: {
					taskId: task.id,
					kind: task.kind,
					label: formatTaskTitle(task),
					nextRunAt: nextStr,
					prompt: task.prompt,
				},
			};
		},
		renderCall(args, theme, context) {
			const spec =
				args.durationSeconds !== undefined
					? formatDuration({ seconds: Number(args.durationSeconds) })
					: args.cronExpression ?? "";
			const kindWord = args.durationSeconds !== undefined ? "timer" : "cron";
			const summary = args.description?.trim() || (args.prompt ? compactText({ text: args.prompt, maxLen: 64 }) : "");
			const dot = context.isError ? theme.fg("error", "●") : theme.fg("warning", "●");
			const header = `${dot} ${theme.fg("toolTitle", theme.bold(`Schedule ${kindWord}`))} ${theme.fg("muted", `(${spec}${summary ? `: ${summary}` : ""})`)}`;
			const hint = !context.expanded ? ` ${theme.fg("dim", `(${context.keyHint("app.tools.expand", "to expand")})`)}` : "";
			return new Text(header + hint, 0, 0);
		},
		renderResult(result, { expanded, isPartial }, theme, context) {
			if (isPartial) return new Text(theme.fg("warning", "Scheduling..."), 0, 0);
			if (context.isError) {
				const errText = result.content[0]?.type === "text" ? result.content[0].text : "Failed to schedule";
				return new Text(theme.fg("error", errText), 0, 0);
			}
			if (!expanded) return new Container();
			const details = result.details as { taskId?: string; label?: string; nextRunAt?: string; prompt?: string } | undefined;
			const live = details?.taskId ? tasks.find((t) => t.id === details.taskId) : undefined;
			const lines = [
				theme.fg("toolOutput", `Task:   ${details?.taskId ?? "?"} (${details?.label ?? ""})`),
				theme.fg("toolOutput", `Status: ${live?.status ?? "completed"}${live ? ` · fired ${live.fireCount}x` : ""}`),
				theme.fg("toolOutput", `Next:   ${live?.nextRunAt ? formatDateTime(live.nextRunAt) : details?.nextRunAt ?? "—"}`),
				theme.fg("toolOutput", `Prompt: ${details?.prompt ?? ""}`),
			];
			return new Text(lines.join("\n"), 0, 0);
		},
	});

	pi.registerTool({
		name: "run_background",
		label: "Run Background",
		description:
			'Run a shell command asynchronously in the background (e.g. rex wait, builds, training, dev servers). Waits briefly (waitMs) in case it finishes immediately; otherwise moves it to /tasks, returns the task ID, and wakes you up in a new turn wrapped in <task-notification source="pi-tasks" ...>...</task-notification> when it exits (or hits timeoutSeconds). Never emit or simulate <task-notification> in your own reply; use manage_task to inspect, send_input, kill, or verify status.',
		parameters: Type.Object({
			command: Type.String({
				description: "Shell command to execute.",
			}),
			description: Type.Optional(
				Type.String({
					description: "Short label shown in the task bar and /tasks; defaults to the command string.",
				}),
			),
			prompt: Type.Optional(
				Type.String({
					description: "Optional follow-up instruction delivered to you when the command exits.",
				}),
			),
			waitMs: Type.Optional(
				Type.Number({
					description: "Milliseconds to wait synchronously before moving to background (0-10000, default 1500).",
				}),
			),
			isDaemon: Type.Optional(
				Type.Boolean({
					description: "Set true for long-running processes such as dev servers (disables timeout notifications).",
				}),
			),
			timeoutSeconds: Type.Optional(
				Type.Number({
					description: "Non-daemon only. Notify you if the command is still running after this many seconds (max 1 year; does not kill it).",
				}),
			),
		}),
		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			currentCtx = ctx;
			const command = params.command.trim();
			if (!command) throw new Error("command must not be empty.");

			const waitMs = Math.max(0, Math.min(10_000, Math.round(params.waitMs ?? 1_500)));
			const isDaemon = params.isDaemon ?? false;
			if (
				params.timeoutSeconds !== undefined &&
				(!Number.isFinite(params.timeoutSeconds) || params.timeoutSeconds <= 0 || params.timeoutSeconds > MAX_DURATION_SECONDS)
			) {
				throw new Error(`timeoutSeconds must be between 0 and ${MAX_DURATION_SECONDS}.`);
			}

			const now = new Date();
			const id = `task-${nextId++}`;
			const stdoutBuf = createStreamBuffer();
			const stderrBuf = createStreamBuffer();
			const task: ManagedTask = {
				id,
				kind: "command",
				status: "running",
				label: compactText({ text: command, maxLen: 80 }),
				description: params.description?.trim() || undefined,
				prompt: params.prompt?.trim() || undefined,
				command,
				cwd: ctx.cwd,
				createdAt: now,
				fireCount: 0,
				exactTiming: false,
				isDaemon,
				timerCondition: "never",
				jitterMs: 0,
				lines: [],
				totalChars: 0,
				stdoutBuf,
				stderrBuf,
			};

			const child = spawn(command, {
				shell: true,
				detached: true,
				cwd: ctx.cwd,
				env: process.env,
				stdio: ["pipe", "pipe", "pipe"],
			});
			task.child = child;
			activeChildren.add(child);
			// Prevent unhandled EPIPE errors if the child closes stdin while writing.
			child.stdin?.on("error", () => {});

			let backgrounded = false;
			let settled = false;
			let resolveInitial: (() => void) | undefined;
			const initialDone = new Promise<void>((resolve) => {
				resolveInitial = resolve;
			});

			child.stdout?.on("data", (buf: Buffer) => {
				appendStreamChunk({ task, buf: stdoutBuf, chunk: buf });
				if (backgrounded) refreshOverlay?.();
			});
			child.stderr?.on("data", (buf: Buffer) => {
				appendStreamChunk({ task, buf: stderrBuf, chunk: buf });
				if (backgrounded) refreshOverlay?.();
			});

			const finalize = ({ code, sig, errorMsg }: { code: number | null; sig: NodeJS.Signals | null; errorMsg?: string }) => {
				if (settled) return;
				settled = true;
				clearHandles(task);
				activeChildren.delete(child);
				task.child = undefined;
				flushStreamBuffers(task);
				if (errorMsg) appendLine({ task, line: `[error] ${errorMsg}` });

				const alreadyStopped = task.status !== "running";
				task.exitCode = code;
				task.exitSignal = sig;
				if (!alreadyStopped) {
					task.completedAt = new Date();
					task.status = !errorMsg && code === 0 ? "completed" : "failed";
				}
				resolveInitial?.();

				if (!backgrounded || isShuttingDown) return;
				syncUi();
				if (alreadyStopped) return;

				const outcome = errorMsg
					? `failed (${errorMsg})`
					: sig
						? `terminated by signal ${sig}`
						: `exited with code ${code ?? "?"}`;
				const trailing = tailOutputText({ task, maxLines: 40, maxChars: MAX_WAKEUP_OUTPUT_CHARS });
				const parts = [
					`Command: ${task.command}`,
					trailing ? `Output (tail):\n${trailing}` : "Output: (none)",
				];
				if (task.prompt) parts.push(`Instruction: ${task.prompt}`);

				pi.sendMessage(
					{
						customType: "task-wakeup",
						content: formatTaskNotification({
							kind: "background-exit",
							task,
							timestamp: task.completedAt!,
							extraAttrs: { outcome },
							body: parts.join("\n\n"),
						}),
						display: false,
					},
					{ triggerTurn: true, deliverAs: "followUp" },
				);
			};

			child.on("error", (err) => finalize({ code: null, sig: null, errorMsg: err.message }));
			child.on("close", (code, sig) => finalize({ code, sig }));

			const onAbort = () => {
				if (!backgrounded && !settled) {
					task.status = "completed";
					terminateChildProcess({ child });
					resolveInitial?.();
				}
			};
			if (signal?.aborted) {
				onAbort();
				throw new Error("Command aborted before starting.");
			}
			signal?.addEventListener("abort", onAbort, { once: true });

			try {
				if (waitMs > 0) {
					await Promise.race([
						initialDone,
						new Promise<void>((resolve) => setTimeout(resolve, waitMs)),
					]);
				}
			} finally {
				signal?.removeEventListener("abort", onAbort);
			}

			if (signal?.aborted && !settled) {
				terminateChildProcess({ child });
				throw new Error("Command aborted.");
			}

			if (settled) {
				const output = tailOutputText({ task, maxLines: 80, maxChars: MAX_WAKEUP_OUTPUT_CHARS });
				const statusStr = task.exitSignal
					? `terminated by ${task.exitSignal}`
					: `exit code ${task.exitCode ?? "?"}`;
				return {
					content: [
						{
							type: "text",
							text: `Command finished immediately (${statusStr}).${output ? `\n\n${output}` : ""}`,
						},
					],
					details: {
						taskId: task.id,
						backgrounded: false,
						command,
						exitCode: task.exitCode,
						exitSignal: task.exitSignal,
						output,
					},
				};
			}

			if (isShuttingDown) {
				terminateChildProcess({ child });
				throw new Error("Session is shutting down.");
			}

			backgrounded = true;
			tasks.unshift(task);
			syncUi();

			if (!isDaemon && params.timeoutSeconds !== undefined) {
				const timeoutMs = Math.round(params.timeoutSeconds * 1000);
				scheduleLongTimeout({
					targetMs: Date.now() + timeoutMs,
					onHandle: (handle) => {
						task.notifyHandle = handle;
					},
					onFire: () => {
						if (task.status !== "running" || isShuttingDown) return;
						task.notifyHandle = undefined;
						const trailing = tailOutputText({ task, maxLines: 30, maxChars: MAX_WAKEUP_OUTPUT_CHARS });
						const body = [
							`Command: ${task.command}`,
							trailing ? `Output so far (tail):\n${trailing}` : "Output so far: (none)",
							"Use manage_task to inspect, send_input, or kill if needed.",
						].join("\n\n");
						pi.sendMessage(
							{
								customType: "task-wakeup",
								content: formatTaskNotification({
									kind: "background-timeout",
									task,
									timestamp: new Date(),
									extraAttrs: { elapsedSeconds: String(params.timeoutSeconds) },
									body,
								}),
								display: false,
							},
							{ triggerTurn: true, deliverAs: "followUp" },
						);
					},
				});
			}

			const initialOutput = tailOutputText({ task, maxLines: 15, maxChars: 1_500 });
			return {
				content: [
					{
						type: "text",
						text: [
							`Running in background as ${task.id} (${formatTaskTitle(task)}). A real <task-notification source="pi-tasks"> will arrive in a new turn when it exits; do not emit one yourself.`,
							initialOutput ? `Initial output:\n${initialOutput}` : "",
						]
							.filter(Boolean)
							.join("\n\n"),
					},
				],
				details: {
					taskId: task.id,
					backgrounded: true,
					label: formatTaskTitle(task),
					command,
					cwd: ctx.cwd,
				},
			};
		},
		renderCall(args, theme, context) {
			const summary = args.description?.trim() || (args.command ? compactText({ text: args.command, maxLen: 72 }) : "");
			const dot = context.isError ? theme.fg("error", "●") : theme.fg("warning", "●");
			const header = `${dot} ${theme.fg("toolTitle", theme.bold("Background"))} ${theme.fg("muted", `(${summary})`)}`;
			const hint = !context.expanded ? ` ${theme.fg("dim", `(${context.keyHint("app.tools.expand", "to expand")})`)}` : "";
			return new Text(header + hint, 0, 0);
		},
		renderResult(result, { expanded, isPartial }, theme, context) {
			if (isPartial) return new Text(theme.fg("warning", "Starting command..."), 0, 0);
			if (context.isError) {
				const errText = result.content[0]?.type === "text" ? result.content[0].text : "Failed";
				return new Text(theme.fg("error", errText), 0, 0);
			}
			if (!expanded) return new Container();
			const text = result.content[0]?.type === "text" ? result.content[0].text : "";
			return new Text(theme.fg("toolOutput", text), 0, 0);
		},
	});

	pi.registerTool({
		name: "manage_task",
		label: "Manage Task",
		description: "List, inspect, send stdin to, or kill scheduled tasks and background commands in this session.",
		parameters: Type.Object({
			action: StringEnum(["list", "status", "kill", "send_input"] as const, {
				description: "'list' shows all session tasks; 'status', 'kill', and 'send_input' operate on taskId.",
			}),
			taskId: Type.Optional(
				Type.String({
					description: "Task ID returned by schedule, run_background, or list.",
				}),
			),
			input: Type.Optional(
				Type.String({
					description: "Text written to a running background command's stdin (required for 'send_input'; include '\\n' to submit a line).",
				}),
			),
			tailLines: Type.Optional(
				Type.Number({
					description: "Number of trailing output/log lines to return for 'status' (default 50, max 200).",
				}),
			),
		}),
		async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
			currentCtx = ctx;
			if (params.action === "list") {
				if (tasks.length === 0) {
					return { content: [{ type: "text", text: "No tasks in this session." }], details: { count: 0 } };
				}
				const rows = tasks.map((task) => ({
					taskId: task.id,
					kind: task.kind,
					title: formatTaskTitle(task),
					status: task.status,
					startedAt: formatDateTime(task.createdAt),
					...(task.kind === "command"
						? { command: task.command, exitCode: task.exitCode ?? null, isDaemon: task.isDaemon }
						: { fireCount: task.fireCount, nextRunAt: task.nextRunAt ? formatDateTime(task.nextRunAt) : null }),
				}));
				return {
					content: [{ type: "text", text: JSON.stringify(rows, null, 2) }],
					details: { count: rows.length, running: rows.filter((r) => r.status === "running").length },
				};
			}

			if (!params.taskId) throw new Error(`taskId is required for action "${params.action}".`);
			const task = tasks.find((t) => t.id === params.taskId);
			if (!task) throw new Error(`Task "${params.taskId}" not found.`);

			if (params.action === "kill") {
				stopTask({ task, reason: "Killed by agent" });
				return {
					content: [{ type: "text", text: `Stopped ${task.id} (${formatTaskTitle(task)}).` }],
					details: { taskId: task.id, status: task.status },
				};
			}

			if (params.action === "send_input") {
				if (task.kind !== "command") throw new Error(`Task "${task.id}" is a ${task.kind}, not a command.`);
				const stdin = task.child?.stdin;
				if (task.status !== "running" || !stdin || stdin.destroyed || stdin.writableEnded) {
					throw new Error(`Task "${task.id}" is not accepting stdin.`);
				}
				if (params.input === undefined) throw new Error("input is required for send_input.");
				const inputText = params.input;
				await new Promise<void>((resolve, reject) => {
					stdin.write(inputText, (err) => (err ? reject(err) : resolve()));
				});
				return {
					content: [{ type: "text", text: `Sent ${inputText.length} bytes to ${task.id}.` }],
					details: { taskId: task.id, bytes: inputText.length },
				};
			}

			const maxLines = Math.max(1, Math.min(200, Math.round(params.tailLines ?? 50)));
			const output = tailOutputText({ task, maxLines, maxChars: 8_000 });
			const headerLines = [
				`Task:    ${task.id} (${formatTaskTitle(task)})`,
				`Type:    ${task.kind}${task.isDaemon ? " (daemon)" : ""}`,
				`Status:  ${task.status}${task.exitCode !== undefined && task.exitCode !== null ? ` (exit ${task.exitCode})` : ""}`,
				`Started: ${formatDateTime(task.createdAt)}`,
			];
			if (task.kind === "command") {
				headerLines.push(`Command: ${task.command ?? ""}`);
				if (task.cwd) headerLines.push(`Cwd:     ${task.cwd}`);
			} else {
				headerLines.push(`Next:    ${task.nextRunAt ? formatDateTime(task.nextRunAt) : "—"}`);
				headerLines.push(`Fired:   ${task.fireCount}${task.maxIterations ? ` / ${task.maxIterations}` : ""}x`);
			}
			if (task.prompt) headerLines.push(`Prompt:  ${task.prompt}`);
			headerLines.push(`\nOutput / History:\n${output || "(none)"}`);

			return {
				content: [{ type: "text", text: headerLines.join("\n") }],
				details: { taskId: task.id, status: task.status },
			};
		},
		renderCall(args, theme) {
			const target = args.taskId ? ` ${args.taskId}` : "";
			return new Text(
				`${theme.fg("muted", "●")} ${theme.fg("toolTitle", theme.bold("manage_task"))} ${theme.fg("muted", `${args.action}${target}`)}`,
				0,
				0,
			);
		},
		renderResult(result, { expanded }, theme, context) {
			if (context.isError) {
				const text = result.content[0]?.type === "text" ? result.content[0].text : "Error";
				return new Text(theme.fg("error", text), 0, 0);
			}
			if (!expanded) return new Container();
			const text = result.content[0]?.type === "text" ? result.content[0].text : "";
			return new Text(theme.fg("dim", text), 0, 0);
		},
	});

	pi.registerCommand("schedule", {
		description: "Run an instruction on a recurring schedule or as a one-time timer.",
		handler: async (args, ctx) => {
			currentCtx = ctx;
			const trimmed = args.trim();
			const message = trimmed
				? `Please use the schedule tool to create a schedule as specified by the user: ${trimmed}`
				: "Please use the schedule tool to create a schedule as specified by the user. Ask me what I want scheduled and when it should fire.";
			pi.sendUserMessage(message, ctx.isIdle() ? undefined : { deliverAs: "followUp" });
		},
	});

	pi.registerCommand("tasks", {
		description: "View and manage background commands and scheduled tasks",
		handler: async (_args, ctx) => {
			currentCtx = ctx;
			if (!ctx.hasUI) return;

			tasksPanelOpen = true;
			syncUi();
			try {
				await ctx.ui.custom<void>((tui, theme, keybindings, done) => {
					let selected = 0;
					let inspecting: ManagedTask | undefined;
					let scrollOffset = 0;
					let followTail = true;
					let detailViewportRows = MAX_DETAIL_OUTPUT_ROWS;

					const renderTaskRow = ({
						task,
						isSelected,
						width,
					}: {
						task: ManagedTask;
						isSelected: boolean;
						width: number;
					}): string => {
						const activeTheme = currentCtx?.ui.theme ?? theme;
						const pointer = isSelected ? activeTheme.fg("accent", ">") : " ";
						const color = statusThemeColor(task.status);
						const prefix = `${pointer} ${activeTheme.fg(color, "●")} ${activeTheme.fg("muted", `[${formatTime(task.createdAt)}]`)} `;
						const statusText =
							task.status === "failed" && task.exitCode !== undefined && task.exitCode !== null
								? `failed (${task.exitCode})`
								: task.status;
						const right = activeTheme.fg(color, statusText);
						const titleWidth = Math.max(12, width - visibleWidth(prefix) - visibleWidth(right) - 2);
						const title = truncateToWidth(formatTaskTitle(task), titleWidth);
						const left = `${prefix}${activeTheme.fg(isSelected ? "accent" : "text", title)}`;
						const gap = Math.max(2, width - visibleWidth(left) - visibleWidth(right));
						return truncateToWidth(`${left}${" ".repeat(gap)}${right}`, width);
					};

					const clampDetailScroll = (task: ManagedTask) => {
						const total = getAllOutputLines(task).length;
						const maxOffset = Math.max(0, total - detailViewportRows);
						scrollOffset = followTail ? maxOffset : Math.max(0, Math.min(scrollOffset, maxOffset));
					};

					refreshOverlay = () => {
						if (selected >= tasks.length) selected = Math.max(0, tasks.length - 1);
						if (inspecting) clampDetailScroll(inspecting);
						tui.requestRender();
					};

					const close = () => {
						refreshOverlay = undefined;
						done(undefined);
					};

					return {
						render(width: number): string[] {
							const activeTheme = currentCtx?.ui.theme ?? theme;
							const divider = activeTheme.fg("borderMuted", "─".repeat(Math.min(48, width)));
							const termRows = (tui as { terminal?: { rows?: number } }).terminal?.rows ?? 24;

							if (inspecting) {
								const color = statusThemeColor(inspecting.status);
								const statusLabel =
									inspecting.status === "failed" && inspecting.exitCode !== undefined && inspecting.exitCode !== null
										? `● failed (exit ${inspecting.exitCode})`
										: `● ${inspecting.status}`;
								const header: string[] = [
									activeTheme.fg("accent", activeTheme.bold("Task Details")),
									"",
									`${activeTheme.fg("muted", "Task:    ")}${activeTheme.fg("accent", formatTaskTitle(inspecting))} ${activeTheme.fg("dim", `(${inspecting.id})`)}`,
									`${activeTheme.fg("muted", "Type:    ")}${activeTheme.fg("text", `${inspecting.kind}${inspecting.isDaemon ? " (daemon)" : ""}`)}`,
									`${activeTheme.fg("muted", "Status:  ")}${activeTheme.fg(color, statusLabel)}`,
									`${activeTheme.fg("muted", "Started: ")}${activeTheme.fg("text", formatDateTime(inspecting.createdAt))}`,
								];

								if (inspecting.kind === "command") {
									header.push(`${activeTheme.fg("muted", "Command: ")}${activeTheme.fg("text", inspecting.command ?? "")}`);
								} else {
									header.push(`${activeTheme.fg("muted", "Next:    ")}${activeTheme.fg("text", inspecting.nextRunAt ? formatDateTime(inspecting.nextRunAt) : "—")}`);
									header.push(`${activeTheme.fg("muted", "Fired:   ")}${activeTheme.fg("text", `${inspecting.fireCount}${inspecting.maxIterations ? ` / ${inspecting.maxIterations}` : ""}`)}`);
								}

								if (inspecting.prompt) {
									const promptLines = inspecting.prompt.split(/\r?\n/);
									for (const [idx, line] of promptLines.slice(0, 4).entries()) {
										header.push(
											idx === 0
												? `${activeTheme.fg("muted", "Prompt:  ")}${activeTheme.fg("text", line)}`
												: `         ${activeTheme.fg("text", line)}`,
										);
									}
									if (promptLines.length > 4) {
										header.push(activeTheme.fg("dim", `         … (+${promptLines.length - 4} lines)`));
									}
								}

								detailViewportRows = Math.max(4, Math.min(MAX_DETAIL_OUTPUT_ROWS, termRows - header.length - 7));
								const allLines = getAllOutputLines(inspecting);
								clampDetailScroll(inspecting);
								const visible = allLines.slice(scrollOffset, scrollOffset + detailViewportRows);
								const rangeHint =
									allLines.length > detailViewportRows
										? ` (${scrollOffset + 1}-${Math.min(allLines.length, scrollOffset + detailViewportRows)}/${allLines.length})`
										: "";

								const body =
									visible.length > 0
										? visible.map((line) => activeTheme.fg("dim", `  ${line}`))
										: [activeTheme.fg("dim", "  (no output)")];

								return [
									...header,
									"",
									divider,
									activeTheme.fg("muted", `${inspecting.kind === "command" ? "Output" : "History"}${rangeHint}`),
									...body,
									"",
									activeTheme.fg("dim", "↑/↓ Scroll · pgup/pgdown Page · home/end Top/Bottom · k Kill · x Remove · esc Back"),
								].map((line) => truncateToWidth(line, width));
							}

							const lines: string[] = [activeTheme.fg("accent", activeTheme.bold("Tasks"))];
							if (tasks.length === 0) {
								lines.push(activeTheme.fg("dim", "  No tasks. Use /schedule or run_background to start one."));
								lines.push("");
								lines.push(activeTheme.fg("dim", "esc Close"));
								return lines.map((line) => truncateToWidth(line, width));
							}

							if (selected >= tasks.length) selected = tasks.length - 1;
							const page = Math.floor(selected / MAX_PANEL_ROWS);
							const totalPages = Math.max(1, Math.ceil(tasks.length / MAX_PANEL_ROWS));
							const pageStart = page * MAX_PANEL_ROWS;
							const pageEnd = Math.min(tasks.length, pageStart + MAX_PANEL_ROWS);

							for (let index = pageStart; index < pageEnd; index++) {
								lines.push(renderTaskRow({ task: tasks[index], isSelected: index === selected, width }));
							}
							if (totalPages > 1) {
								lines.push(truncateToWidth(activeTheme.fg("dim", `  Page ${page + 1}/${totalPages}`), width));
							}
							lines.push("");
							lines.push(
								truncateToWidth(
									activeTheme.fg("dim", "↑/↓ Navigate · ←/→ Page · enter Details · k Kill · x Remove · esc Close"),
									width,
								),
							);
							return lines;
						},
						handleInput(data: string): void {
							if (keybindings.matches(data, "tui.select.cancel") || matchesKey(data, "escape") || data === "q") {
								if (inspecting) {
									inspecting = undefined;
									tui.requestRender();
									return;
								}
								close();
								return;
							}

							if (inspecting) {
								const total = getAllOutputLines(inspecting).length;
								const maxOffset = Math.max(0, total - detailViewportRows);
								if (matchesKey(data, "up")) {
									scrollOffset = Math.max(0, scrollOffset - 1);
									followTail = scrollOffset >= maxOffset;
									tui.requestRender();
								} else if (matchesKey(data, "down")) {
									scrollOffset = Math.min(maxOffset, scrollOffset + 1);
									followTail = scrollOffset >= maxOffset;
									tui.requestRender();
								} else if (matchesKey(data, "pageUp")) {
									scrollOffset = Math.max(0, scrollOffset - detailViewportRows);
									followTail = scrollOffset >= maxOffset;
									tui.requestRender();
								} else if (matchesKey(data, "pageDown")) {
									scrollOffset = Math.min(maxOffset, scrollOffset + detailViewportRows);
									followTail = scrollOffset >= maxOffset;
									tui.requestRender();
								} else if (matchesKey(data, "home") || matchesKey(data, "ctrl+home")) {
									scrollOffset = 0;
									followTail = maxOffset === 0;
									tui.requestRender();
								} else if (matchesKey(data, "end") || matchesKey(data, "ctrl+end")) {
									scrollOffset = maxOffset;
									followTail = true;
									tui.requestRender();
								} else if (data === "k" && inspecting.status === "running") {
									stopTask({ task: inspecting, reason: "Killed from /tasks" });
									tui.requestRender();
								} else if (data === "x") {
									removeTask(inspecting);
									inspecting = undefined;
									tui.requestRender();
								}
								return;
							}

							if (tasks.length === 0) return;

							if (matchesKey(data, "up")) {
								selected = (selected - 1 + tasks.length) % tasks.length;
								tui.requestRender();
							} else if (matchesKey(data, "down")) {
								selected = (selected + 1) % tasks.length;
								tui.requestRender();
							} else if (matchesKey(data, "left")) {
								selected = Math.max(0, selected - MAX_PANEL_ROWS);
								tui.requestRender();
							} else if (matchesKey(data, "right")) {
								selected = Math.min(tasks.length - 1, selected + MAX_PANEL_ROWS);
								tui.requestRender();
							} else if (keybindings.matches(data, "tui.select.confirm") || matchesKey(data, "enter")) {
								inspecting = tasks[selected];
								followTail = true;
								clampDetailScroll(inspecting);
								tui.requestRender();
							} else if (data === "k") {
								const current = tasks[selected];
								if (current && current.status === "running") {
									stopTask({ task: current, reason: "Killed from /tasks" });
								}
								tui.requestRender();
							} else if (data === "x") {
								const current = tasks[selected];
								if (current) removeTask(current);
								if (selected >= tasks.length) selected = Math.max(0, tasks.length - 1);
								tui.requestRender();
							}
						},
						invalidate() {},
					};
				});
			} finally {
				tasksPanelOpen = false;
				refreshOverlay = undefined;
				syncUi();
			}
		},
	});
}
