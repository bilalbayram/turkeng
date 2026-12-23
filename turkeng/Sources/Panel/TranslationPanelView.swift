import SwiftUI
import Translation

struct TranslationPanelView: View {
    @Bindable var service: TranslationService
    var presentationState: PanelPresentationState
    @Environment(\.openSettings) private var openSettings
    @FocusState private var focusedField: FocusTarget?
    @State private var copiedMatchID: String?
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var expandedMode = false
    @State private var listContentHeight: CGFloat = 0
    @State private var lastSettledResultsHeight: CGFloat = 0
    @State private var expandedHeaderHeight: CGFloat = Theme.Size.compactHeight

    private var activeHeaderHeight: CGFloat {
        expandedMode ? expandedHeaderHeight : Theme.Size.compactHeight
    }

    private enum FocusTarget: Hashable {
        case shortInput
        case longInput
    }

    private var isLongInput: Bool {
        service.inputText.count > 50 || service.inputText.contains("\n")
    }

    private var hasInput: Bool {
        !service.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasPanelContent: Bool {
        !service.matches.isEmpty || service.isTranslating || service.statusMessage != nil
    }

    /// Compact 56pt single-bar state when idle; expands downward once typing produces content or multiline input.
    private var isCompact: Bool {
        !hasPanelContent && !expandedMode
    }

    private var maxResultsHeight: CGFloat {
        expandedMode ? Theme.Size.expandedResultsMaxHeight : Theme.Size.shortResultsMaxHeight
    }

    private var resolvedResultsHeight: CGFloat {
        let fallback = lastSettledResultsHeight > 0 ? lastSettledResultsHeight : 72
        let measured = listContentHeight > 0 ? listContentHeight : fallback
        return min(measured, maxResultsHeight)
    }

    private var hasPrimaryWithAlternatives: Bool {
        service.matches.count > 1 && service.matches.first?.isPrimary == true
    }

    private var selectedMatchID: String? {
        if let id = service.selectedMatchID, service.matches.contains(where: { $0.id == id }) {
            return id
        }
        guard service.matches.indices.contains(service.selectedIndex) else { return nil }
        return service.matches[service.selectedIndex].id
    }

    var body: some View {
        // Use a stable ZStack so `header` (and its TextField) is NEVER torn down or rebuilt
        // when `isCompact` flips from true -> false on the first typed character.
        ZStack(alignment: .top) {
            if !isCompact {
                bodyArea
                    .frame(maxWidth: .infinity)
            }

            header
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.height
                } action: { newHeight in
                    if expandedMode, abs(newHeight - expandedHeaderHeight) > 0.5, newHeight > 0 {
                        expandedHeaderHeight = newHeight
                    }
                }
        }
        .overlay(alignment: .bottom) {
            if !isCompact {
                bottomBar
            }
        }
        .frame(width: Theme.Size.panelWidth)
        .paletteSurface(cornerRadius: Theme.Radius.panel)
        .onKeyPress(phases: [.down]) { keyPress in
            guard keyPress.modifiers.contains(.command) else { return .ignored }
            guard keyPress.characters.lowercased() == "r" else { return .ignored }
            service.toggleReverseDirection()
            return .handled
        }
        .onKeyPress(.downArrow) {
            if expandedMode { return .ignored }
            service.selectNext()
            return .handled
        }
        .onKeyPress(.upArrow) {
            if expandedMode { return .ignored }
            service.selectPrevious()
            return .handled
        }
        .translationTask(service.appleTranslationConfiguration) { session in
            await service.performAppleTranslation(using: session)
        }
        .onChange(of: service.inputText) {
            clearCopyFeedback()
            syncExpandedModeWithInput()
            service.onUserInputEdited()
        }
        .onChange(of: expandedMode) {
            focusedField = expandedMode ? .longInput : .shortInput
        }
        .onChange(of: service.matches.isEmpty) { _, isEmpty in
            if isEmpty { listContentHeight = 0 }
        }
        .onChange(of: isCompact) { _, compact in
            if compact {
                listContentHeight = 0
                lastSettledResultsHeight = 0
                expandedHeaderHeight = Theme.Size.compactHeight
            }
        }
        .onChange(of: presentationState.focusToken) {
            clearCopyFeedback()
            syncExpandedModeWithInput()
            focusedField = expandedMode ? .longInput : .shortInput
        }
        .onChange(of: presentationState.openSettingsToken) {
            openSettings()
        }
        .onAppear {
            syncExpandedModeWithInput()
            focusedField = expandedMode ? .longInput : .shortInput
        }
    }

    private func syncExpandedModeWithInput() {
        let shouldExpand = isLongInput
        if expandedMode != shouldExpand {
            expandedMode = shouldExpand
        }
    }

    // MARK: - Floating transparent header (structurally fixed)

    private var header: some View {
        HStack(alignment: expandedMode ? .top : .center, spacing: 0) {
            // Leading inset matches row content (Spacing.md * 2 = 16pt).
            Spacer().frame(width: Theme.Spacing.md * 2)

            Image(systemName: "magnifyingglass")
                .font(Theme.Typography.headerIcon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: Theme.Size.headerIconSlot)
                .padding(.top, expandedMode ? Theme.Spacing.xs : 0)

            Spacer().frame(width: Theme.Spacing.xl)

            inputView

            headerTrailingControls
        }
        .frame(minHeight: Theme.Size.headerHeight)
        .padding(.vertical, Theme.Size.headerPadding)
        .frame(maxWidth: .infinity)
    }

    private var headerTrailingControls: some View {
        HStack(spacing: 0) {
            if hasInput, let direction = service.currentDirection {
                Spacer().frame(width: Theme.Spacing.md)
                directionButton(direction)
                    .padding(.top, expandedMode ? 2 : 0)
            }

            if isCompact {
                Spacer().frame(width: Theme.Spacing.md)
                SettingsCircleButton()
                Spacer().frame(width: Theme.Spacing.lg)
            } else {
                Spacer().frame(width: Theme.Spacing.md * 2)
            }
        }
    }

    // MARK: - Body / results area (underlaps floating header and bottom bar)

    @ViewBuilder
    private var bodyArea: some View {
        if service.isTranslating && service.matches.isEmpty {
            statusRow(message: "Translating…") {
                Image(systemName: "progress.indicator")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .symbolEffect(.variableColor.iterative)
            }
            .frame(minHeight: min(lastSettledResultsHeight, maxResultsHeight), alignment: .top)
            .padding(.top, activeHeaderHeight)
            .padding(.bottom, Theme.Size.bottomBarHeight)
        } else if let statusMessage = service.statusMessage {
            statusRow(message: statusMessage) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.Colors.warning)
            }
            .padding(.top, activeHeaderHeight)
            .padding(.bottom, Theme.Size.bottomBarHeight)
        } else if !service.matches.isEmpty {
            resultsScrollView
        } else {
            // Expanded multiline input before matches arrive.
            Color.clear
                .frame(height: activeHeaderHeight + Theme.Spacing.sm + Theme.Size.bottomBarHeight)
        }
    }

    private var alternativesSectionTitle: String {
        let alternatives = service.matches.dropFirst()
        if !alternatives.isEmpty, alternatives.allSatisfy({ $0.source == .appleIntelligence }) {
            return "Apple Intelligence"
        }
        return "Alternatives"
    }

    private var singleSectionTitle: String {
        if service.matches.allSatisfy({ $0.source == .appleIntelligence }) {
            return "Apple Intelligence"
        }
        return service.matches.count == 1 ? "Translation" : "Translations"
    }

    private var resultsScrollView: some View {
        let matchesSnapshot = service.matches
        let activeID = selectedMatchID
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    if hasPrimaryWithAlternatives, let primary = matchesSnapshot.first {
                        SectionHeader(title: "Translation", isFirst: true)
                        resultRow(match: primary, activeID: activeID)

                        SectionHeader(title: alternativesSectionTitle, isFirst: false)
                        ForEach(Array(matchesSnapshot.dropFirst()), id: \.id) { match in
                            resultRow(match: match, activeID: activeID)
                        }
                    } else {
                        SectionHeader(title: singleSectionTitle, isFirst: true)
                        ForEach(matchesSnapshot, id: \.id) { match in
                            resultRow(match: match, activeID: activeID)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.top, Theme.Spacing.xs)
                .padding(.bottom, Theme.Spacing.md)
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.height
                } action: { newHeight in
                    guard abs(newHeight - listContentHeight) > 0.5 else { return }
                    listContentHeight = newHeight
                    lastSettledResultsHeight = min(newHeight, maxResultsHeight)
                }
                .hideNativeScrollers()
            }
            .safeAreaPadding(.top, activeHeaderHeight)
            .safeAreaPadding(.bottom, Theme.Size.bottomBarHeight)
            .frame(height: activeHeaderHeight + resolvedResultsHeight + Theme.Size.bottomBarHeight)
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .edgeDissolve(topInset: activeHeaderHeight, bottomInset: Theme.Size.bottomBarHeight)
            .thinScrollbar()
            .onChange(of: selectedMatchID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func resultRow(match: TranslationMatch, activeID: String?) -> some View {
        ResultRow(
            match: match,
            isSelected: match.id == activeID,
            isCopied: copiedMatchID == match.id,
            expandedMode: expandedMode
        ) {
            performCopy(matchID: match.id)
        }
        .id(match.id)
    }

    private func statusRow<Leading: View>(
        message: String,
        @ViewBuilder leading: () -> Leading
    ) -> some View {
        HStack(spacing: Theme.Spacing.lg) {
            leading()
                .frame(width: Theme.Size.headerIconSlot)

            Text(message)
                .font(Theme.Typography.rowTitle)
                .foregroundStyle(Theme.Colors.textSecondary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.md * 2)
        .padding(.vertical, Theme.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Floating transparent bottom bar (Liquid Glass controls only)

    private var bottomBar: some View {
        HStack(spacing: 0) {
            SettingsCircleButton()

            Spacer(minLength: 0)

            if !service.matches.isEmpty || hasInput {
                actionCapsule
                    .fixedSize()
            }
        }
        .padding(.horizontal, Theme.Spacing.md)
        .frame(height: Theme.Size.bottomBarHeight)
        .frame(maxWidth: .infinity)
    }

    private var actionCapsule: some View {
        HStack(spacing: Theme.Spacing.xxs) {
            if !service.matches.isEmpty {
                let isCopied = selectedMatchID != nil && copiedMatchID == selectedMatchID
                BarButton(action: performCopySelected) {
                    HStack(spacing: Theme.Spacing.sm) {
                        if isCopied {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.Colors.success)
                            Text("Copied")
                                .font(Theme.Typography.bar)
                                .foregroundStyle(Theme.Colors.success)
                        } else {
                            Text("Copy")
                                .font(Theme.Typography.bar)
                                .foregroundStyle(Theme.Colors.textPrimary)
                            KeyCapChip(text: "↵", style: .outline)
                        }
                    }
                }
                .help("Copy selected translation  ↵")
            }

            if hasInput {
                BarButton(action: { service.toggleReverseDirection() }) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text("Flip")
                            .font(Theme.Typography.bar)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        HStack(spacing: Theme.Spacing.xxs) {
                            KeyCapChip(text: "⌘", style: .outline)
                            KeyCapChip(text: "R", style: .outline)
                        }
                    }
                }
                .help("Reverse translation direction  ⌘R")
            }
        }
        .padding(Theme.Spacing.xs)
        .frosted(in: Capsule())
    }

    // MARK: - Input & header controls

    @ViewBuilder
    private var inputView: some View {
        if expandedMode {
            TextEditor(text: $service.inputText)
                .font(Theme.Typography.expandedField)
                .foregroundStyle(Theme.Colors.textPrimary)
                .scrollContentBackground(.hidden)
                .frame(
                    maxWidth: .infinity,
                    minHeight: Theme.Size.expandedEditorMinHeight,
                    maxHeight: Theme.Size.expandedEditorMaxHeight
                )
                .focused($focusedField, equals: .longInput)
                .onAppear {
                    focusedField = .longInput
                }
                .onKeyPress(phases: [.down]) { keyPress in
                    guard keyPress.key == .return else { return .ignored }
                    guard keyPress.modifiers.isEmpty else { return .ignored }
                    performCopySelected()
                    return .handled
                }
        } else {
            // Keep TextField as the sole structural view with placeholder & ghost text in
            // `.background` so typing character 1 never shifts ZStack child identities.
            TextField("", text: $service.inputText)
                .textFieldStyle(.plain)
                .font(Theme.Typography.searchField)
                .foregroundStyle(Theme.Colors.textPrimary)
                .focused($focusedField, equals: .shortInput)
                .onSubmit {
                    performCopySelected()
                }
                .accessibilityLabel("Translate Turkish to English or English to Turkish")
                .background(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        Text("Translate Turkish ↔ English…")
                            .font(Theme.Typography.searchField)
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .lineLimit(1)
                            .opacity(service.inputText.isEmpty ? 1 : 0)

                        HStack(spacing: 0) {
                            Text(service.inputText)
                                .font(Theme.Typography.searchField)
                                .opacity(0)
                            Text(service.computeGhostText())
                                .font(Theme.Typography.searchField)
                                .foregroundStyle(Theme.Colors.textTertiary)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func directionButton(_ direction: TranslationDirection) -> some View {
        BarButton(chrome: .rounded, action: { service.toggleReverseDirection() }) {
            HStack(spacing: Theme.Spacing.xs) {
                Text(direction.badgeLabel)
                    .font(Theme.Typography.bar)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(Theme.Colors.textSecondary)
        }
        .help("Reverse direction  ⌘R")
    }

    private func clearCopyFeedback() {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        copiedMatchID = nil
    }

    private func performCopySelected() {
        guard let targetID = selectedMatchID else { return }
        performCopy(matchID: targetID)
    }

    private func performCopy(matchID: String) {
        guard service.copy(id: matchID) != nil else { return }
        copyFeedbackTask?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedMatchID = matchID
        }
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Theme.Duration.copyFeedback))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                if copiedMatchID == matchID {
                    copiedMatchID = nil
                }
            }
        }
    }
}

// MARK: - Result row (per-row hover, selection beats hover, continuous 10pt corners)

private struct ResultRow: View {
    let match: TranslationMatch
    let isSelected: Bool
    let isCopied: Bool
    let expandedMode: Bool
    let onTap: () -> Void

    @State private var isHovered = false

    private var fill: Color {
        if isSelected { return Theme.Colors.selection }
        return isHovered ? Theme.Colors.rowHover : .clear
    }

    var body: some View {
        rowContent
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, expandedMode ? Theme.Spacing.lg : Theme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .fill(fill)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .onHover { isHovered = $0 }
            .onTapGesture(perform: onTap)
    }

    @ViewBuilder
    private var rowContent: some View {
        if expandedMode {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Text(match.translation)
                    .font(Theme.Typography.rowTitle)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if match.contextHint != nil || isCopied || !match.isPrimary {
                    HStack(spacing: Theme.Spacing.md) {
                        if let hint = match.contextHint { hintBadge(hint) }
                        Spacer(minLength: 0)
                        trailingMetadata
                    }
                }
            }
        } else {
            HStack(spacing: Theme.Spacing.md) {
                Text(match.translation)
                    .font(Theme.Typography.rowTitle)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)

                if let hint = match.contextHint {
                    hintBadge(hint)
                }

                Spacer(minLength: 0)

                trailingMetadata
            }
        }
    }

    @ViewBuilder
    private var trailingMetadata: some View {
        if isCopied {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                Text("Copied")
                    .font(Theme.Typography.badge)
            }
            .foregroundStyle(Theme.Colors.success)
            .transition(.scale.combined(with: .opacity))
        } else if match.source == .appleIntelligence {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.Colors.textTertiary)
        } else if !match.isPrimary {
            let clamped = match.matchScore.isFinite ? min(max(match.matchScore, 0), 1) : 0
            let pct = Int((clamped * 100).rounded())
            Text("\(pct)%")
                .font(Theme.Typography.score)
                .foregroundStyle(Theme.Colors.textTertiary)
        }
    }

    private func hintBadge(_ hint: String) -> some View {
        Text(hint)
            .font(Theme.Typography.badge)
            .foregroundStyle(Theme.Colors.textSecondary)
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.xxs)
            .background(Theme.Colors.controlSurface, in: Capsule())
    }
}
