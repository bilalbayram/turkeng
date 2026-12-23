import SwiftUI
import Translation

struct TranslationPanelView: View {
    @Bindable var service: TranslationService
    @FocusState private var focusedField: FocusTarget?
    @State private var copiedIndex: Int?
    @State private var expandedMode = false
    @State private var listContentHeight: CGFloat = 0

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
        let measured = listContentHeight > 0 ? listContentHeight : 72
        return min(measured, maxResultsHeight)
    }

    private var hasPrimaryWithAlternatives: Bool {
        service.matches.count > 1 && service.matches.first?.isPrimary == true
    }

    private var selectedMatchID: String? {
        guard service.matches.indices.contains(service.selectedIndex) else { return nil }
        return service.matches[service.selectedIndex].id
    }

    var body: some View {
        Group {
            if isCompact {
                Color.clear.frame(height: 0)
            } else {
                bodyArea
            }
        }
        // Header stays in one structural position across compact <-> expanded so the input never loses focus.
        .safeAreaInset(edge: .top, spacing: 0) {
            header
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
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
            if isLongInput && !expandedMode {
                expandedMode = true
            } else if !isLongInput && expandedMode {
                expandedMode = false
            }
            service.onInputChanged()
        }
        .onChange(of: expandedMode) {
            focusedField = expandedMode ? .longInput : .shortInput
        }
        .onChange(of: service.matches.isEmpty) { _, isEmpty in
            if isEmpty { listContentHeight = 0 }
        }
        .onAppear {
            expandedMode = false
            focusedField = .shortInput
        }
    }

    // MARK: - Floating transparent header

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
        .frame(minHeight: Theme.Size.headerHeight)
        .padding(.vertical, Theme.Size.headerPadding)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Body / results area (no dividers — floats beneath header and bottom bar)

    @ViewBuilder
    private var bodyArea: some View {
        if service.isTranslating && service.matches.isEmpty {
            statusRow(message: "Translating…") {
                Image(systemName: "progress.indicator")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .symbolEffect(.variableColor.iterative)
            }
        } else if let statusMessage = service.statusMessage {
            statusRow(message: statusMessage) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.Colors.warning)
            }
        } else if !service.matches.isEmpty {
            resultsScrollView
        } else {
            // Expanded multiline input before matches arrive.
            Color.clear.frame(height: Theme.Spacing.sm)
        }
    }

    private var resultsScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    if hasPrimaryWithAlternatives {
                        SectionHeader(title: "Translation", isFirst: true)
                        resultRow(at: 0, match: service.matches[0])

                        SectionHeader(title: "Alternatives", isFirst: false)
                        ForEach(1..<service.matches.count, id: \.self) { index in
                            resultRow(at: index, match: service.matches[index])
                        }
                    } else {
                        SectionHeader(
                            title: service.matches.count == 1 ? "Translation" : "Translations",
                            isFirst: true
                        )
                        ForEach(Array(service.matches.enumerated()), id: \.element.id) { index, match in
                            resultRow(at: index, match: match)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.top, Theme.Spacing.xs)
                .padding(.bottom, Theme.Spacing.md)
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.height
                } action: { newHeight in
                    listContentHeight = newHeight
                }
                .hideNativeScrollers()
            }
            .frame(height: resolvedResultsHeight)
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .edgeDissolve()
            .thinScrollbar()
            .onChange(of: selectedMatchID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func resultRow(at index: Int, match: TranslationMatch) -> some View {
        ResultRow(
            match: match,
            isSelected: index == service.selectedIndex,
            isCopied: copiedIndex == index,
            expandedMode: expandedMode
        ) {
            service.selectedIndex = index
            performCopy()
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
                let isCopied = copiedIndex == service.selectedIndex
                BarButton(action: performCopy) {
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
                    performCopy()
                    return .handled
                }
        } else {
            ZStack(alignment: .leading) {
                if service.inputText.isEmpty {
                    Text("Translate Turkish ↔ English…")
                        .font(Theme.Typography.searchField)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }

                HStack(spacing: 0) {
                    Text(service.inputText)
                        .font(Theme.Typography.searchField)
                        .opacity(0)
                    Text(service.computeGhostText())
                        .font(Theme.Typography.searchField)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .allowsHitTesting(false)

                TextField("", text: $service.inputText)
                    .textFieldStyle(.plain)
                    .font(Theme.Typography.searchField)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .focused($focusedField, equals: .shortInput)
                    .onSubmit {
                        performCopy()
                    }
                    .accessibilityLabel("Translate Turkish to English or English to Turkish")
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

    private func performCopy() {
        guard service.copySelected() != nil else { return }
        let idx = service.selectedIndex
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedIndex = idx
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Duration.copyFeedback) {
            withAnimation(.easeOut(duration: 0.2)) {
                if copiedIndex == idx {
                    copiedIndex = nil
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
        } else if !match.isPrimary {
            let pct = Int(match.matchScore * 100)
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
