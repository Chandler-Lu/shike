import AppIntents
import WidgetKit
import SwiftUI
import ShikeCore

struct CountdownGroupEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "倒数日分组")
    static var defaultQuery = CountdownGroupQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
    static var all: Self { .init(id: "all", name: "全部日子") }
}
struct CountdownGroupQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [CountdownGroupEntity] {
        let snapshot = try CountdownSnapshotStorage.read() ?? CountdownSnapshot()
        return identifiers.map { .init(id: $0, name: snapshot.name(for: $0) ?? "分组已删除") }
    }
    func suggestedEntities() async throws -> [CountdownGroupEntity] { Self.groups() }
    func defaultResult() async -> CountdownGroupEntity? { .all }
    static func groups() -> [CountdownGroupEntity] {
        [.all, .init(id: "none", name: "未分类")] + ((try? CountdownSnapshotStorage.read())?.categories ?? []).map { .init(id: $0.id.uuidString, name: $0.name) }
    }
}
struct CountdownDayEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "指定日子")
    static var defaultQuery = CountdownDayQuery()
    // Optional AppEntity pickers do not consistently offer a system Clear action.
    // Keep the UUID identifier type so existing widget configurations still resolve.
    static let unselectedID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    static let automaticID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static var automatic: Self { .init(id: automaticID, name: "默认", date: "从所选分组自动补齐") }
    static var unselected: Self { .init(id: unselectedID, name: "留空", date: "整个小组件只显示一个日子") }
    var id: UUID
    var name: String
    var date: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(date)") }
}
struct CountdownDayQuery: EntityStringQuery {
    private func choices() -> [CountdownDayEntity] {
        [CountdownDayEntity.automatic, .unselected] + ((try? CountdownSnapshotStorage.read())?.items ?? []).map {
            CountdownDayEntity(id: $0.id, name: $0.title, date: $0.anchorDate.description)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func entities(for identifiers: [UUID]) async throws -> [CountdownDayEntity] {
        let values = choices()
        return identifiers.map { id in values.first { $0.id == id } ?? .init(id: id, name: "日子已删除", date: "请重新选择") }
    }
    func suggestedEntities() async throws -> [CountdownDayEntity] { choices() }
    func defaultResult() async -> CountdownDayEntity? { .automatic }
    func entities(matching string: String) async throws -> [CountdownDayEntity] {
        choices().filter { $0.id == CountdownDayEntity.automaticID || $0.id == CountdownDayEntity.unselectedID || string.isEmpty || $0.name.localizedStandardContains(string) }
    }
}
struct CountdownWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "选择展示日子"
    static var description = IntentDescription("可按顺序指定日子。选择“默认”会从所选分组补齐其余位置。任一项选择“留空”，整个小组件只显示一个日子。")
    @Parameter(title: "显示分组") var group: CountdownGroupEntity?
    @Parameter(title: "第一个日子（可选）") var countdown: CountdownDayEntity?
    @Parameter(title: "第二个日子（可选）") var secondCountdown: CountdownDayEntity?
    init() { group = .all }
    init(group: CountdownGroupEntity) { self.group = group }
}
struct CountdownWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: CountdownSnapshot?
    let group: String
    var unavailable = false
    var countdownID: UUID? = nil
    var secondCountdownID: UUID? = nil
    private var slotIDs: [UUID] { [countdownID, secondCountdownID].compactMap { $0 } }
    private var specifiedIDs: [UUID] {
        slotIDs.filter { $0 != CountdownDayEntity.unselectedID && $0 != CountdownDayEntity.automaticID }
    }
    var hasSpecifiedDays: Bool { !specifiedIDs.isEmpty }
    private var hasEmptySlot: Bool { slotIDs.contains(CountdownDayEntity.unselectedID) }
    var usesGroupLayout: Bool { !hasSpecifiedDays && !hasEmptySlot }
    private var groupEntries: [Countdown] { snapshot?.entries(in: group, now: date) ?? [] }
    var displayedEntries: [Countdown] {
        guard hasSpecifiedDays else {
            return hasEmptySlot ? Array(groupEntries.prefix(1)) : groupEntries
        }
        var seen = Set<UUID>()
        let fixed = specifiedIDs.filter { seen.insert($0).inserted }.compactMap { id in
            snapshot?.items.first { $0.id == id }?.countdown
        }
        // A missing parameter alongside a fixed day is a legacy single-day configuration.
        guard slotIDs.contains(CountdownDayEntity.automaticID) else { return fixed }
        let candidates = groupEntries.filter { !seen.contains($0.id) }
        guard let day = fixed.first, let firstCandidate = candidates.first else { return fixed + candidates }

        // Keep the chosen slot and alternate directions when both are available.
        let automaticFirst = countdownID == CountdownDayEntity.automaticID
        let preferElapsed = automaticFirst ? CountdownDisplayValue.widgetDay(firstCandidate, now: date).phase == .elapsed
                                           : CountdownDisplayValue.widgetDay(day, now: date).phase != .elapsed
        let defaults = CountdownWidgetSelection(candidates, limitPerSection: candidates.count, now: date)
        let (leading, trailing) = preferElapsed ? (defaults.elapsed, defaults.upcoming) : (defaults.upcoming, defaults.elapsed)
        var result: [Countdown] = []
        for index in 0..<max(leading.count, trailing.count) {
            if index < leading.count { result.append(leading[index]) }
            if index < trailing.count { result.append(trailing[index]) }
        }
        result.insert(day, at: automaticFirst ? 1 : 0)
        return result
    }
    func selection(from entries: [Countdown]? = nil, limitPerSection: Int = 1) -> CountdownWidgetSelection {
        CountdownWidgetSelection(entries ?? displayedEntries, limitPerSection: limitPerSection, now: date, preserveOrder: hasSpecifiedDays)
    }
    var timelineDates: [Date] {
        // Another candidate can become the first automatic day at its own midnight.
        let candidates = hasEmptySlot && !hasSpecifiedDays ? groupEntries : displayedEntries
        return CountdownPresentation.timelineDates(candidates, now: date)
    }
    var displayedName: String? { hasSpecifiedDays ? "指定日子" : snapshot?.name(for: group) }
    var routeGroup: String { hasSpecifiedDays ? "all" : group }
    static var preview: Self {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        let titles = ["下一次，一起去看海", "每年的小小纪念", "回家吃一顿饭", "在一起的日子", "第一次远行", "开始新的生活"]
        let offsets = [12, 30, 46, -1421, -290, -873]
        let entries = titles.enumerated().map {
            var value = Countdown(title: $0.element, date: CivilDate(calendar.date(byAdding: .day, value: offsets[$0.offset], to: .now)!))
            value.pinned = $0.offset == 0 || $0.offset == 3
            return value
        }
        return Self(date: .now, snapshot: CountdownSnapshot(entries: entries), group: "all")
    }
}
struct CountdownWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CountdownWidgetEntry { .preview }
    func snapshot(for configuration: CountdownWidgetIntent, in context: Context) async -> CountdownWidgetEntry {
        context.isPreview ? .preview : load(configuration)
    }
    func timeline(for configuration: CountdownWidgetIntent, in context: Context) async -> Timeline<CountdownWidgetEntry> {
        let value = load(configuration)
        return Timeline(entries: value.timelineDates.map { .init(date: $0, snapshot: value.snapshot, group: value.group, unavailable: value.unavailable, countdownID: value.countdownID, secondCountdownID: value.secondCountdownID) }, policy: .atEnd)
    }
    func recommendations() -> [AppIntentRecommendation<CountdownWidgetIntent>] {
        #if os(watchOS)
        if #available(watchOS 26, *) { return [] }
        #endif
        return CountdownGroupQuery.groups().map { AppIntentRecommendation(intent: CountdownWidgetIntent(group: $0), description: $0.name) }
    }
    private func load(_ configuration: CountdownWidgetIntent) -> CountdownWidgetEntry {
        do { return .init(date: .now, snapshot: try CountdownSnapshotStorage.read(), group: configuration.group?.id ?? "all", countdownID: configuration.countdown?.id, secondCountdownID: configuration.secondCountdown?.id) }
        catch { return .init(date: .now, snapshot: nil, group: configuration.group?.id ?? "all", unavailable: true, countdownID: configuration.countdown?.id, secondCountdownID: configuration.secondCountdown?.id) }
    }
}

struct CountdownWidgetView: View {
    let entry: CountdownWidgetEntry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if [.accessoryInline, .accessoryCircular, .accessoryRectangular].contains(family) {
            CountdownLockScreenContent(entry: entry, family: family)
                .containerBackground(for: .widget) { Color.clear }
        } else {
            desktopContent
        }
        #else
        desktopContent
        #endif
    }
    private var desktopContent: some View {
        CountdownWidgetContent(entry: entry, family: family)
            .containerBackground(for: .widget) { CompanionPaper() }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// Lock Screen uses the system's monochrome treatment and small accessory canvas.
struct CountdownLockScreenContent: View {
    let entry: CountdownWidgetEntry
    let family: WidgetFamily
    private var emptyMessage: String {
        if entry.unavailable { return "打开拾刻计划重试" }
        if entry.snapshot == nil { return "打开拾刻计划添加日子" }
        if entry.hasSpecifiedDays { return "日子已删除，请重新选择" }
        if entry.snapshot?.name(for: entry.group) == nil { return "请重新选择分组" }
        return "这个分组还没有日子"
    }
    var body: some View {
        let selection = entry.selection()
        Group {
            if let primary = selection.primary {
                let value = CountdownDisplayValue.widgetDay(primary, now: entry.date)
                switch family {
                case .accessoryInline:
                    Label("\(value.label) · \(primary.title)", systemImage: value.phase == .elapsed ? "heart" : "calendar")
                case .accessoryCircular:
                    ZStack {
                        AccessoryWidgetBackground()
                        VStack(spacing: 1) {
                            Text(value.phase == .today ? "就在" : value.status).font(.system(size: 10))
                            Text(value.phase == .today ? "今天" : "\(value.days)天")
                                .font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.45).widgetAccentable()
                            Text(primary.title).font(.system(size: 9)).lineLimit(1)
                        }.padding(4)
                    }.accessibilityElement(children: .ignore).accessibilityLabel("\(primary.title)，\(value.label)")
                default:
                    VStack(alignment: .leading, spacing: 3) {
                        Text(primary.title).font(.headline).lineLimit(1).widgetAccentable()
                        Text(value.label).font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.6)
                        if let secondary = selection.secondary {
                            HStack(spacing: 4) {
                                Text(secondary.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(CountdownDisplayValue.widgetDay(secondary, now: entry.date).label).lineLimit(1).fixedSize()
                            }.font(.caption2)
                        } else {
                            Text(value.date.description + (primary.calendar == .chinese ? " · 农历" : ""))
                                .font(.caption2).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 3) { Image(systemName: "calendar.badge.plus"); Text("打开拾刻").font(.system(size: 10)) }
                }.accessibilityLabel(emptyMessage)
            } else {
                Label(emptyMessage, systemImage: "calendar.badge.plus").font(.caption)
            }
        }
        .foregroundStyle(.primary)
        .privacySensitive()
        .widgetURL(CountdownRoute(group: entry.routeGroup, id: selection.primary?.id).url)
    }
}
#endif
struct CountdownWidgetContent: View {
    let entry: CountdownWidgetEntry
    let family: WidgetFamily
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .body) private var titleScale: CGFloat = 1
    private var accent: Color { scheme == .dark ? CompanionStyle.lightBlue : CompanionStyle.blue }
    private var ink: Color { scheme == .dark ? Color(red: 0.91, green: 0.94, blue: 0.89) : Color(red: 0.16, green: 0.21, blue: 0.26) }
    private var isSmall: Bool {
        #if os(watchOS)
        false
        #else
        family == .systemSmall
        #endif
    }
    private var isLarge: Bool {
        #if os(watchOS)
        false
        #else
        family == .systemLarge
        #endif
    }
    private var sectionLimit: Int { isLarge ? (typeSize.isAccessibilitySize ? 2 : 3) : 1 }
    private var isAccessory: Bool {
        #if os(macOS) || targetEnvironment(macCatalyst)
        false
        #else
        family == .accessoryRectangular
        #endif
    }
    private var secondaryInk: Color { ink.opacity(0.7) }
    private var memoryColor: Color { scheme == .dark ? Color(red: 0.69, green: 0.85, blue: 0.73) : Color(red: 0.25, green: 0.44, blue: 0.34) }
    var body: some View {
        let snapshot = entry.snapshot
        let name = entry.displayedName
        let entries = entry.displayedEntries
        let selection = entry.selection(from: entries, limitPerSection: sectionLimit)
        VStack(alignment: .leading, spacing: isSmall ? 5 : 8) {
            if snapshot == nil || name == nil || entries.isEmpty {
                Label("拾刻计划 · 倒数日", systemImage: "heart.text.clipboard").font(.caption)
                Spacer(minLength: 0)
                Text(emptyMessage(snapshot: snapshot, name: name)).font(CompanionStyle.handwriting(isAccessory ? 13 : 19))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else if isAccessory {
                // Use all three Watch rows for days, without a group heading.
                accessory(entries: entries)
            } else if isSmall, let primary = selection.primary {
                small(primary: primary, secondary: selection.secondary, name: name!)
            } else {
                if !entry.usesGroupLayout {
                    dayCards(Array(entries.prefix(sectionLimit * 2))).frame(maxHeight: .infinity)
                } else if !selection.upcoming.isEmpty && !selection.elapsed.isEmpty {
                    dayColumns(selection.upcoming, selection.elapsed, inlineStatus: false)
                } else {
                    singleSection(selection.upcoming.isEmpty ? selection.elapsed : selection.upcoming,
                                  elapsed: selection.upcoming.isEmpty)
                        .frame(maxHeight: .infinity)
                }
                yearFooter()
            }
        }
        .foregroundStyle(ink)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .widgetURL(CountdownRoute(group: entry.routeGroup, id: isSmall ? selection.primary?.id : nil).url)
    }

    private func small(primary: Countdown, secondary: Countdown?, name: String) -> some View {
        let value = CountdownDisplayValue.widgetDay(primary, now: entry.date)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: value.phase == .elapsed ? "heart" : "sun.max")
            }.font(.system(size: 10)).foregroundStyle(secondaryInk)
            title(primary, size: 16, lines: typeSize.isAccessibilitySize ? 1 : 2)
            dayCount(primary, size: 32, inlineStatus: true)
            dateCaption(primary, showCalendar: false)
            Spacer(minLength: 0)
            if let secondary {
                CompanionUnderline().stroke(CompanionStyle.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(height: 2).accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(secondary.title).font(.system(size: 12 * titleScale)).lineLimit(1)
                    Spacer(minLength: 0)
                    shortCount(secondary).font(.system(size: 10, weight: .medium, design: .rounded))
                        .frame(maxWidth: 88, alignment: .trailing).fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func dayCards(_ entries: [Countdown]) -> some View {
        if entries.count == 1 || (isLarge && entries.count == 2) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(entries.indices, id: \.self) { index in
                    if startsSection(entries, at: index) {
                        sectionHeading(elapsed: isElapsed(entries[index]))
                    }
                    dayCard(entries[index], titleSize: isLarge ? 22 : 16, countSize: isLarge ? 44 : 32, inlineStatus: true)
                }
            }
        } else {
            let pairs = stride(from: 0, to: entries.count, by: 2)
            dayColumns(pairs.map { entries[$0] }, pairs.compactMap { $0 + 1 < entries.count ? entries[$0 + 1] : nil }, inlineStatus: true)
        }
    }

    private func dayCard(_ value: Countdown, titleSize: CGFloat, countSize: CGFloat, inlineStatus: Bool) -> some View {
        Link(destination: CountdownRoute(group: entry.routeGroup, id: value.id).url) {
            VStack(alignment: .leading, spacing: 3) {
                title(value, size: titleSize, lines: 2)
                ZStack(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                    Text("0").font(CompanionStyle.handwriting(countSize)).hidden().accessibilityHidden(true)
                    dayCount(value, size: countSize, inlineStatus: inlineStatus)
                }
                dateCaption(value, showCalendar: inlineStatus || isLarge)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func isElapsed(_ day: Countdown) -> Bool {
        CountdownDisplayValue.widgetDay(day, now: entry.date).phase == .elapsed
    }

    private func startsSection(_ column: [Countdown], at row: Int) -> Bool {
        column.indices.contains(row) && (row == 0 || isElapsed(column[row]) != isElapsed(column[row - 1]))
    }

    private func dayColumns(_ left: [Countdown], _ right: [Countdown], inlineStatus: Bool) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: inlineStatus ? 12 : 24, verticalSpacing: isLarge ? 7 : 4) {
            ForEach(0..<max(left.count, right.count), id: \.self) { row in
                if startsSection(left, at: row) || startsSection(right, at: row) {
                    GridRow {
                        if left.indices.contains(row), right.indices.contains(row), isElapsed(left[row]) == isElapsed(right[row]) {
                            sectionHeading(elapsed: isElapsed(left[row])).gridCellColumns(2)
                        } else {
                            columnHeading(left, row: row)
                            columnHeading(right, row: row)
                        }
                    }
                }
                GridRow(alignment: .top) {
                    sectionCell(left, row: row, inlineStatus: inlineStatus)
                    sectionCell(right, row: row, inlineStatus: inlineStatus)
                }
            }
        }
        .overlay {
            if !inlineStatus {
                Rectangle().fill(ink.opacity(0.12)).frame(width: 1).accessibilityHidden(true).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private func columnHeading(_ values: [Countdown], row: Int) -> some View {
        if row < values.count {
            sectionHeading(elapsed: isElapsed(values[row]))
        } else {
            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func sectionCell(_ values: [Countdown], row: Int, inlineStatus: Bool) -> some View {
        if row < values.count {
            dayCard(values[row], titleSize: 16, countSize: isLarge ? 26 : 30, inlineStatus: inlineStatus)
                .overlay(alignment: .bottom) {
                    if !inlineStatus && row + 1 < values.count {
                        CompanionUnderline().stroke(ink.opacity(0.13), lineWidth: 0.8).frame(height: 1).accessibilityHidden(true)
                    }
                }
        } else {
            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]).accessibilityHidden(true)
        }
    }

    private func singleSection(_ values: [Countdown], elapsed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeading(elapsed: elapsed)
            ForEach(values) { value in
                Link(destination: CountdownRoute(group: entry.routeGroup, id: value.id).url) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            title(value, size: 17)
                            dateCaption(value, showCalendar: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        dayCount(value, size: isLarge ? 24 : 22, inlineStatus: false)
                            .frame(width: 115, alignment: .trailing)
                    }.frame(maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func sectionHeading(elapsed: Bool) -> some View {
        Label(elapsed ? "已经走过" : "值得期待", systemImage: elapsed ? "heart" : "sun.max")
            .font(.system(size: 11, weight: .medium)).foregroundStyle(elapsed ? memoryColor : accent)
            .lineLimit(1).minimumScaleFactor(0.8).widgetAccentable()
    }

    private func title(_ value: Countdown, size: CGFloat, lines: Int = 1) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // WidgetKit can truncate mixed-script titles early with the bundled handwriting font.
            Text(value.title).font(.system(size: size * titleScale)).foregroundStyle(ink)
                .lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
            if value.pinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(secondaryInk) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dayCount(_ countdown: Countdown, size: CGFloat, inlineStatus: Bool) -> some View {
        let value = CountdownDisplayValue.widgetDay(countdown, now: entry.date)
        return Group {
            if value.phase == .today {
                Text(value.status).font(CompanionStyle.handwriting(size * 0.7))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if inlineStatus { Text(value.status).font(.system(size: 10)) }
                    Text("\(value.days)").font(CompanionStyle.handwriting(size)).monospacedDigit()
                    Text("天").font(CompanionStyle.handwriting(13))
                }
            }
        }
        .foregroundStyle(value.phase == .elapsed ? memoryColor : accent)
        .lineLimit(1).minimumScaleFactor(0.7).widgetAccentable()
        .accessibilityElement(children: .ignore).accessibilityLabel(value.label)
    }

    private func shortCount(_ countdown: Countdown) -> some View {
        let value = CountdownDisplayValue.widgetDay(countdown, now: entry.date)
        return Text(value.phase == .today ? "今天" : "\(value.phase == .elapsed ? "已" : "余")\(value.days)天")
            .foregroundStyle(value.phase == .elapsed ? memoryColor : accent).lineLimit(1).minimumScaleFactor(0.7)
    }

    private func dateCaption(_ countdown: Countdown, showCalendar: Bool) -> some View {
        let value = CountdownDisplayValue.widgetDay(countdown, now: entry.date)
        let suffix = showCalendar && countdown.calendar == .chinese ? " · 农历" : ""
        return Text(value.date.description + suffix)
            .font(.system(size: 10)).monospacedDigit().foregroundStyle(secondaryInk).lineLimit(1).minimumScaleFactor(0.8)
    }

    private func yearFooter() -> some View {
        let progress = YearProgress(now: entry.date, timeZone: .current)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("今年已过 \(progress.elapsedDays) 天")
                Spacer(minLength: 0)
                Text("还剩 \(progress.totalDays - progress.elapsedDays) 天")
            }.font(.system(size: 10)).foregroundStyle(secondaryInk).lineLimit(1)
            GeometryReader { proxy in
                Capsule().fill(ink.opacity(0.08))
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: renderingMode == .fullColor
                                                      ? [accent.opacity(0.7), CompanionStyle.green, Color(red: 0.96, green: 0.87, blue: 0.46)]
                                                      : [.primary, .primary.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * progress.fraction).widgetAccentable()
                    }
            }.frame(height: 4).accessibilityHidden(true)
        }
    }

    private func accessory(entries: [Countdown]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(entries.prefix(3))) { value in
                Link(destination: CountdownRoute(group: entry.routeGroup, id: value.id).url) {
                    HStack(spacing: 8) {
                        Text(value.title).font(CompanionStyle.handwriting(14)).lineLimit(1).foregroundStyle(ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(CountdownDisplayValue.widgetDay(value, now: entry.date).label)
                            .font(.system(.subheadline, design: .rounded, weight: .semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(accent).widgetAccentable()
                    }.frame(maxHeight: .infinity)
                }.buttonStyle(.plain)
            }
        }
    }
    private func emptyMessage(snapshot: CountdownSnapshot?, name: String?) -> String {
        if entry.unavailable { return "暂时无法读取，打开拾刻计划重试。" }
        if snapshot == nil {
            #if os(watchOS)
            return "打开 iPhone 上的拾刻计划，开始同步。"
            #else
            return "打开拾刻计划，记下值得期待的日子。"
            #endif
        }
        if entry.hasSpecifiedDays { return "指定日子已删除，请重新选择。" }
        if name == nil { return "分组已删除，请重新选择。" }
        return "这个分组，还没有日子。"
    }
}

