import SwiftUI

struct AtuinMenuView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var activities: [Span: Activity]?
    @ViewState private var failed = false
    @AppStorage("dateRange") private var span = Span.days30
    @ViewState private var models = false
    @ViewState private var showTokens = false
    @ViewState private var showDetails = false
    @ViewState private var selected: Int?
    @ViewState private var hover: Int?
    @ViewState private var revision = 0
    @ViewState private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Menu {
                    Picker("Date range", selection: $span) {
                        ForEach(Span.allCases, id: \.self) { option in
                            if [.thisWeek, .thisMonth, .thisYear, .all].contains(option) { Divider() }
                            Text(option.rawValue).tag(option)
                        }
                    }.pickerStyle(.inline).labelsHidden()
                } label: {
                    Label(span.rawValue, systemImage: "calendar")
                }
                .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                .accessibilityLabel("Date range: \(span.rawValue)")
                .onChange(of: span) { selected = nil; hover = nil }
                Spacer(minLength: 4)
                Picker("Measure", selection: $showTokens) {
                    Text("Threads").tag(false)
                    Text("Tokens").tag(true)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
            }
            if failed {
                Text("Couldn’t load threads. Check that `atuin threads list` works, then refresh.").foregroundStyle(.secondary)
            } else if let activity = activities?[span] {
                report(activity)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
            Divider()
            HStack {
                Text("Atuin Menu").foregroundStyle(.secondary)
                Spacer()
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh threads").disabled(loading)
                    .keyboardShortcut("r")
                Menu {
                    Button("Quit Atuin Menu") { NSApp.terminate(nil) }.keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                .accessibilityLabel("Atuin Menu options")
            }.font(.callout)
        }
        .padding(16).frame(width: 340)
        .task(id: revision) {
            selected = nil
            hover = nil
            loading = true
            failed = false
            let result = await Task.detached { () -> [Span: Activity]? in
                guard let threads = try? ThreadRecord.load() else { return nil }
                let now = Date()
                return Dictionary(uniqueKeysWithValues: Span.allCases.map { ($0, Activity(threads, span: $0, now: now)) })
            }.value
            guard !Task.isCancelled else { return }
            activities = result
            failed = result == nil
            loading = false
        }
    }

    private func breakdown(_ bucket: ActivityBucket) -> Breakdown {
        showTokens ? bucket.tokens : bucket.threads
    }

    private func amount(_ count: Int) -> String {
        guard showTokens else { return count.formatted() }
        return count.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    private func tokenDetails(_ bucket: ActivityBucket) -> some View {
        let usage = bucket.usage
        return VStack(alignment: .leading, spacing: 8) {
            Text("Reported tokens").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 5) {
                ForEach([("Fresh input", usage.input), ("Cache reads", usage.cache_read),
                         ("Cache writes", usage.cache_write), ("Output", usage.output),
                         ("Of which reasoning", usage.reasoning)], id: \.0) { item in
                    GridRow {
                        Text(item.0).foregroundStyle(.secondary)
                        Text(item.1?.formatted() ?? "—").monospacedDigit().gridColumnAlignment(.trailing)
                    }
                }
                Divider()
                GridRow {
                    Text("Total")
                    Text(bucket.tokens.count.formatted()).monospacedDigit()
                }
            }
            Text("\(bucket.withTokens) of \(bucket.threads.count) threads have token counts.").font(.caption)
            Text("All usage is grouped by the thread’s start date and reported model. Reasoning is included in output.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(14).frame(width: 266)
    }

    private func report(_ activity: Activity) -> some View {
        let focus = (hover ?? selected).flatMap { activity.dates.indices.contains($0) ? $0 : nil }
        let bucket = focus.map { activity.buckets[$0] } ?? activity.total
        let count = breakdown(bucket).count
        let total = breakdown(activity.total)
        let leaders = (models ? total.models : total.agents)
            .lazy.filter { $0.name != "Unreported" }.prefix(3).map(\.name)
        let trends = Array(leaders)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(amount(count)).font(.title.bold()).monospacedDigit().help(count.formatted())
                    .accessibilityLabel("\(count) \(showTokens ? "tokens" : "threads")")
                if showTokens {
                    Button { showDetails.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Token breakdown").help("Token breakdown")
                        .popover(isPresented: $showDetails) { tokenDetails(bucket) }
                }
                Spacer(minLength: 0)
                Text(focus.map { activity.periods[$0] } ?? activity.range)
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                if selected != nil {
                    Button { selected = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear selected period")
                }
            }
            bars(activity, trends: trends)
            Divider()
            Picker("Breakdown", selection: $models) {
                Text("Agents").tag(false)
                Text("Models").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            ranking(breakdown(bucket), trends: trends)
                .animation(reduceMotion ? nil : .snappy, value: models)
        }
    }

    private let colors: [Color] = [.blue, .orange, .teal]

    private func stack(_ bucket: Breakdown, trends: [String]) -> some View {
        let rows = models ? bucket.models : bucket.agents
        let counts = trends.map { name in rows.first { $0.name == name }?.count ?? 0 }
        return GeometryReader { geo in
            VStack(spacing: 0) {
                Color.secondary.opacity(bucket.count == 0 ? 0.25 : 0.6)
                ForEach(counts.indices.reversed(), id: \.self) { i in
                    colors[i].frame(height: geo.size.height * CGFloat(counts[i]) / CGFloat(max(1, bucket.count)))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private func bars(_ activity: Activity, trends: [String]) -> some View {
        let focus = hover ?? selected
        let peak = max(1, activity.buckets.map { breakdown($0).count }.max() ?? 0)
        return VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(activity.buckets.indices, id: \.self) { i in
                    let count = breakdown(activity.buckets[i]).count
                    let height = 82 * CGFloat(count) / CGFloat(peak)
                    Button { selected = selected == i ? nil : i } label: {
                        stack(breakdown(activity.buckets[i]), trends: trends)
                            .opacity(focus == nil ? 0.9 : focus == i ? 1 : 0.35)
                            .frame(height: max(2, height))
                            .padding(.horizontal, activity.buckets.count > 16 ? 1 : 3)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(activity.periods[i]), \(count) \(showTokens ? "tokens" : "threads")")
                    .accessibilityHint(selected == i ? "Clear selection" : "Select period")
                    .onHover { inside in
                        if inside { hover = i } else if hover == i { hover = nil }
                    }
                }
            }.frame(height: 82)
            HStack {
                Text(activity.label(activity.dates[0]))
                Spacer()
                if activity.dates.count > 1 { Text(activity.label(activity.dates[activity.dates.count - 1])) }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func logo(for name: String) -> some View {
        let agents = ["Pi": "pi", "Copilot": "githubcopilot", "OpenCode": "opencode",
                      "Oh My Pi": "omp", "Claude Code": "claudecode-color", "Codex": "codex-color"]
        let families = [
            ("gpt", "openai"), ("codex", "codex-color"), ("gemini", "gemini-color"),
            ("claude", "claude-color"), ("opus", "claude-color"), ("deepseek", "deepseek-color"),
            ("glm", "zai"), ("grok", "grok"), ("mimo", "xiaomimimo"), ("qwen", "qwen-color"),
            ("kimi", "kimi-color"), ("gemma", "gemma-color"), ("lfm", "liquid"),
            ("nemotron", "nvidia-color"), ("minimax", "minimax-color"), ("smollm", "huggingface-color"),
            ("muse-spark", "meta-color")
        ]
        let id = name.lowercased()
        let key = models ? families.first { id.contains($0.0) }?.1 : agents[name]
        if let key, let image = NSImage(named: key) {
            Image(nsImage: image).renderingMode(key.hasSuffix("-color") ? .original : .template)
                .resizable().scaledToFit()
        } else {
            Image(systemName: models ? "cpu" : "terminal").font(.title3).foregroundStyle(.secondary)
        }
    }

    private func ranking(_ bucket: Breakdown, trends: [String]) -> some View {
        let rows = models ? bucket.models : bucket.agents
        return ScrollView {
            if rows.isEmpty { Text(showTokens ? "No tokens recorded." : "No threads started in this period.").foregroundStyle(.secondary).padding(.top, 24) }
            LazyVStack(spacing: 0) {
                ForEach(rows, id: \.name) { row in
                    let share = Double(row.count) / Double(max(1, bucket.count))
                    let color = trends.firstIndex(of: row.name).map { colors[$0] } ?? Color.secondary
                    HStack(spacing: 9) {
                        logo(for: row.name)
                            .frame(width: 20, height: 20).accessibilityHidden(true)
                        VStack(spacing: 4) {
                            HStack {
                                Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                                Spacer()
                                Text(share < 0.005 ? "<1%" : share.formatted(.percent.precision(.fractionLength(0))))
                                    .foregroundStyle(.secondary).font(.caption)
                                Text(amount(row.count)).monospacedDigit().fixedSize().help(row.count.formatted())
                                    .frame(minWidth: showTokens ? 52 : 30, alignment: .trailing)
                            }
                            GeometryReader { geo in
                                Capsule().fill(.quaternary).overlay(alignment: .leading) {
                                    Capsule().fill(color.opacity(0.9))
                                        .frame(width: geo.size.width * share)
                                }
                            }.frame(height: 3).accessibilityHidden(true)
                        }
                    }
                    .frame(height: 38)
                    .accessibilityElement(children: .combine)
                }
            }
        }.frame(height: 228).id(models).id(showTokens).scrollBounceBehavior(.basedOnSize)
    }
}
