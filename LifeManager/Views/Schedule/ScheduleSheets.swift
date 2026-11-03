import SwiftUI
import SwiftData
import PhotosUI
import EventKit

// MARK: - AI 识别日程

/// 通过课程表截图或一句自然语言,AI 解析生成日程
struct ScheduleAIParseSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var textInput = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var photoData: Data?
    @State private var parsed: [ParsedScheduleItem] = []
    @State private var selected: Set<UUID> = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var followUp = ""
    @State private var exchanges: [String] = []
    @State private var parseTask: Task<Void, Never>?
    @State private var photoTask: Task<Void, Never>?
    @State private var loadingPhoto = false
    @State private var revision = UUID()

    var body: some View {
        NavigationStack {
            Form {
                Section("输入") {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("选择日程／课表截图", systemImage: "photo.on.rectangle.angled")
                    }
                    if photoData != nil {
                        Text("已选择截图 ✓")
                            .font(.footnote)
                            .foregroundStyle(Theme.deficitGood)
                    }
                    if photoData != nil {
                        Button("移除截图", role: .destructive) { photoTask?.cancel(); photoData = nil; photoItem = nil; loadingPhoto = false }
                    }
                    if loadingPhoto { ProgressView("读取截图…") }
                    TextField("或直接输入,如:周三下午3点到5点社团会议", text: $textInput, axis: .vertical)
                        .lineLimit(2...4).accessibilityIdentifier("scheduleInitialInput")
                }

                Section {
                    Button {
                        parse()
                    } label: {
                        HStack {
                            if isLoading {
                                ProgressView()
                                Text("解析中…")
                            } else {
                                Label("开始 AI 解析", systemImage: "sparkles")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(loadingPhoto || isLoading || (photoData == nil && textInput.trimmingCharacters(in: .whitespaces).isEmpty))
                } footer: {
                    Text("支持文字、课表或日程截图，也可同时提供。生成草稿后可继续用文字调整，确认所选条目后才保存。")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !exchanges.isEmpty {
                    Section("文字互动") {
                        ForEach(Array(exchanges.enumerated()), id: \.offset) { _, text in Text(text).font(.footnote) }
                    }
                }
                if !parsed.isEmpty {
                    Section("继续调整草稿") {
                        TextField("例如：把会议改到周四，地点改为图书馆", text: $followUp, axis: .vertical)
                            .lineLimit(2...4).accessibilityIdentifier("scheduleFollowUpInput")
                        Button("按文字调整草稿") { parse(refining: true) }
                            .disabled(isLoading || followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Text("仅调整本次未导入的草稿；不会修改已保存日程。重按「开始 AI 解析」会重新生成草稿。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("解析结果(\(selected.count)/\(parsed.count) 已选)") {
                        ForEach(parsed) { item in
                            parseRow(item)
                        }
                    }
                    Section {
                        Button {
                            importSelected()
                        } label: {
                            Text("导入所选日程")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(selected.isEmpty || isLoading)
                    }
                }
            }
            .navigationTitle("AI 识别日程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoTask?.cancel(); loadingPhoto = true; photoData = nil
                photoTask = Task {
                    defer { if !Task.isCancelled { loadingPhoto = false } }
                    do {
                        let data = try await item.loadTransferable(type: Data.self)
                        let jpeg = await Task.detached(priority: .userInitiated) {
                            data.flatMap { UIImage(data: $0) }.flatMap { ImageStore.downscale($0).jpegData(compressionQuality: 0.75) }
                        }.value
                        guard !Task.isCancelled else { return }
                        photoData = jpeg
                        if jpeg == nil { errorMessage = "截图读取失败，请重新选择。" }
                    } catch { if !Task.isCancelled { errorMessage = "截图读取失败，请重试。" } }
                }
            }
            .onDisappear { parseTask?.cancel(); photoTask?.cancel(); revision = UUID() }
        }
    }

    private func parseRow(_ item: ParsedScheduleItem) -> some View {
        Button {
            guard item.toScheduleItem(colorHex: "#5B8DEF") != nil else { return }
            if selected.contains(item.id) {
                selected.remove(item.id)
            } else {
                selected.insert(item.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(item.id) ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                    Text(describe(item) + (item.toScheduleItem(colorHex: "#5B8DEF") == nil ? " · 日期或时间无效，请用文字补充" : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .buttonStyle(.plain)
    }

    private func describe(_ item: ParsedScheduleItem) -> String {
        var parts: [String] = []
        if let wd = item.weekday, (1...7).contains(wd) {
            parts.append("每周\(AppFormat.weekdayName(wd))")
        } else if let date = item.date {
            parts.append(date)
        }
        parts.append("\(item.start)-\(item.end)")
        if let loc = item.location, !loc.isEmpty { parts.append(loc) }
        return parts.joined(separator: " · ")
    }

    private func parse(refining: Bool = false) {
        parseTask?.cancel(); revision = UUID()
        let token = revision
        let input = refining ? followUp : textInput
        let previous = refining ? parsed : []
        let screenshot = refining ? nil : photoData
        isLoading = true; errorMessage = nil
        parseTask = Task {
            defer { if token == revision { isLoading = false } }
            do {
                let result = try await AIService.shared.parseSchedule(text: input, imageJPEG: screenshot, previous: previous)
                guard !Task.isCancelled, token == revision else { return }
                parsed = result
                selected = Set(result.filter { $0.toScheduleItem(colorHex: "#5B8DEF") != nil }.map(\.id))
                if !refining { exchanges = [] }
                exchanges.append("你：" + (input.isEmpty ? "识别截图" : input))
                exchanges.append("AI：草稿现有 \(result.count) 项，可导入 \(selected.count) 项。请核对日期、时间与地点。")
                if exchanges.count > 12 { exchanges = Array(exchanges.suffix(12)) }
                if refining { followUp = "" }
                if result.isEmpty { errorMessage = "当前草稿为空；如需添加日程，可补充输入后重新解析。" }
            } catch {
                guard !Task.isCancelled, token == revision else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func importSelected() {
        guard !isLoading else { return }
        let palette = Theme.scheduleColors
        let models = parsed.filter { selected.contains($0.id) }.enumerated().compactMap { index, item in
            item.toScheduleItem(colorHex: palette[index % palette.count])
        }
        guard !models.isEmpty else { errorMessage = "没有有效的所选日程，请补充日期和时间。"; return }
        for model in models { context.insert(model) }
        do { try context.save(); dismiss() }
        catch { context.rollback(); errorMessage = "导入失败：\(error.localizedDescription)" }
    }

}

// MARK: - 系统日历导入

struct CalendarImportSheet: View {
    let initialDate: Date

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var events: [EKEvent] = []
    @State private var selected: Set<String> = []
    @State private var granted: Bool?
    @State private var loading = true

    private var weekStart: Date { initialDate.startOfWeek }
    private var weekEnd: Date { weekStart.addingDays(7) }

    var body: some View {
        NavigationStack {
            Group {
                if granted == false {
                    VStack(spacing: 14) {
                        Image(systemName: "calendar.badge.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("尚未获得日历访问权限")
                            .font(.subheadline)
                        Button("去授权") {
                            Task { await load() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if loading {
                    ProgressView().padding(.top, 100)
                } else if events.isEmpty {
                    ContentUnavailableView("本周没有日程事件", systemImage: "calendar")
                } else {
                    List {
                        Section {
                            ForEach(events, id: \.self) { event in
                                eventRow(event)
                            }
                        } footer: {
                            Text("事件将作为单次日程导入本周。")
                        }
                    }
                }
            }
            .navigationTitle("导入系统日历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("导入 \(selected.count)") { importSelected() }
                        .disabled(selected.isEmpty)
                }
            }
            .task { await load() }
        }
    }

    private func eventRow(_ event: EKEvent) -> some View {
        let key = selectionKey(event)
        return Button {
            if selected.contains(key) {
                selected.remove(key)
            } else {
                selected.insert(key)
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color(cgColor: event.calendar.cgColor))
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title ?? "(无标题)")
                        .font(.subheadline)
                    Text("\(event.startDate.asTimeString) - \(event.endDate.asTimeString)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if selected.contains(key) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func selectionKey(_ event: EKEvent) -> String {
        "\(event.eventIdentifier ?? "unknown")-\(Int(event.startDate.timeIntervalSince1970))"
    }

    private func load() async {
        loading = true
        granted = await CalendarService.shared.requestAccess()
        if granted == true {
            events = CalendarService.shared.events(from: weekStart, to: weekEnd)
        }
        loading = false
    }

    private func importSelected() {
        for event in events where selected.contains(selectionKey(event)) {
            context.insert(CalendarService.scheduleItem(from: event))
        }
        try? context.save()
        dismiss()
    }
}
