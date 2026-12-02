import SwiftUI

struct CardView: View {
    @State private var path: String

    init(initialPath: String = "/me") {
        _path = State(initialValue: initialPath)
    }

    private var isSection: Bool {
        ["/me", "/e", "/members"].contains(path)
    }

    var body: some View {
        VStack(spacing: 0) {
            if isSection {
                Picker("Card", selection: $path) {
                    Text("我的卡片").tag("/me")
                    Text("活动券").tag("/e")
                    Text("社员墙").tag("/members")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 680)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }

            CardRouteContent(path: path, session: CardClient.shared.loginRevision)
                .id(path + CardClient.shared.loginRevision.uuidString)
        }
        .background(Color.canvas)
        .navigationTitle("Card")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CardRouteContent: View {
    let path: String
    let session: UUID

    @Environment(\.scenePhase) private var scenePhase
    @State private var page: CardPage?
    @State private var error: String?
    @State private var accessIssue: CardError?
    @State private var notice: String?
    @State private var usingCachedCopy = false
    @State private var loading = false
    @State private var submitting = false
    @State private var loggingOut = false
    @State private var showLogin = false
    @State private var preferWebLogin = false
    @State private var edit: EditSelection?
    @State private var showLogout = false
    @State private var visible = false
    @State private var request = UUID()
    @State private var fieldEdits = [String: String]()
    @State private var ticketVerified = false
    @State private var displayedRevision: UUID?

    private struct EditSelection: Identifiable {
        let id = UUID()
        let card: MemberCard
        let page: CardPage
    }

    private struct LoadKey: Equatable {
        let active: Bool
        let contentRevision: UUID
    }

    private var isEventDetail: Bool { path.hasPrefix("/e/") }
    private var active: Bool { visible && scenePhase == .active && !showLogin && !loggingOut }
    private var loadKey: LoadKey {
        LoadKey(active: active, contentRevision: CardClient.shared.contentRevision)
    }
    private var mayPoll: Bool {
        active && isEventDetail && page?.hasParticipantTicket == true && !submitting
    }

    var body: some View {
        AdaptivePage { columns in
            ScrollView {
                VStack(spacing: 20) {
                    if loading && page == nil { ProgressView("正在载入 Card") }
                    if let error, page?.claim != true { failureView(error) }
                    if usingCachedCopy {
                        NoticeView(message: "暂时无法更新，正在显示上次加载的内容。", symbol: "wifi.slash")
                    }
                    if let notice, !isEventDetail { Text(notice).font(.callout).foregroundStyle(Color.brand) }
                    if let page { content(page, columns: columns) }
                }
                .pageContent(maxWidth: path == "/members" || path == "/e" || page?.guestWallet != nil ? AppLayout.gridMaxWidth : 760)
            }
        }
        .privacySensitive()
        .refreshable { await load(force: true) }
        .toolbar {
            Button("刷新 Card", systemImage: "arrow.clockwise") { Task { await load(force: true) } }
                .disabled(loading || submitting || loggingOut)
            Menu {
                Button("重新授权") { beginLogin() }
                Button("退出登录", role: .destructive) { showLogout = true }
            } label: {
                Label("Card 菜单", systemImage: "ellipsis")
            }
            .disabled(submitting || loggingOut)
        }
        .sheet(isPresented: $showLogin) {
            CardLoginView(preferWeb: preferWebLogin) { showLogin = false }
        }
        .sheet(item: $edit) { selection in
            CardEditView(card: selection.card, initial: selection.page.fields, swatchHues: selection.page.swatchHues) { updated in
                guard session == CardClient.shared.loginRevision else { return }
                display(updated)
                notice = "卡片已保存"
            }
        }
        .confirmationDialog("退出 Card 登录？", isPresented: $showLogout) {
            Button("退出登录", role: .destructive) {
                loggingOut = true
                clearDisplay()
                Task {
                    await CardClient.shared.logout(preservingLogto: AuthStore.shared.isLoggedIn)
                    loggingOut = false
                }
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false; clearDisplay() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                ticketVerified = false
                displayedRevision = nil
            }
            if phase == .background { clearDisplay() }
        }
        .task(id: loadKey) {
            guard active, displayedRevision != loadKey.contentRevision else { return }
            await load()
        }
        .task(id: mayPoll) {
            guard mayPoll else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard mayPoll, !Task.isCancelled else { return }
                if !loading { await load(force: true) }
            }
        }
    }

    private func accessTitle(_ issue: CardError) -> String {
        if case .accessDenied = issue { return "此账号无法访问此页" }
        return "需要 Card 授权"
    }

    private func failureView(_ message: String) -> some View {
        Card {
            if let accessIssue {
                Text(accessTitle(accessIssue)).font(.headline)
            }
            Text(message).font(.callout).foregroundStyle(.secondary)
            HStack {
                if accessIssue != nil { Button("登录 Card") { beginLogin() } }
                Button("重试") { Task { await load(force: true) } }
            }
            .buttonStyle(.bordered)
            .disabled(loading || submitting)
        }
    }

    @ViewBuilder private func content(_ page: CardPage, columns: Int) -> some View {
        if path == "/members" {
            Text("\(page.cards.count) 位社员").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: AppLayout.columns(2), spacing: 20) {
                ForEach(page.cards) { card in
                    detailLink(card.path) { MemberCardView(card: card, compact: true) }
                }
            }
            if page.cards.isEmpty { Text("暂无社员卡").foregroundStyle(.secondary) }
        } else if path == "/e" {
            if page.events.isEmpty {
                CardPassView(pass: nil).frame(maxWidth: 280)
                Text("近期暂无活动").font(.headline)
                Text("有新活动时，可在这里领取专属活动券").font(.caption).foregroundStyle(.secondary)
            } else {
                eventRows(page.events, columns: columns)
            }
            if !page.pastTitle.isEmpty {
                SectionHeading(title: page.pastTitle)
                eventRows(page.pastEvents, columns: columns)
            }
        } else if isEventDetail {
            eventDetail(page)
        } else if path == "/me", let wallet = page.guestWallet {
            guestWallet(wallet, columns: columns)
        } else if let card = page.cards.first {
            MemberCardView(card: card).frame(maxWidth: 320)
            Text("点击翻面 · 轻拖查看光泽").font(.caption).foregroundStyle(.secondary)
            if path == "/me" {
                Button("装扮我的卡片") { edit = EditSelection(card: card, page: page) }
                    .buttonStyle(.borderedProminent)
                    .disabled(loading)
            }
        }
    }

    @ViewBuilder private func detailLink<Label: View>(_ route: String, @ViewBuilder label: () -> Label) -> some View {
        if CardRoute.page(route), route.hasPrefix("/e/") || route.hasPrefix("/members/") {
            NavigationLink { CardView(initialPath: route) } label: { label() }.buttonStyle(.plain)
        } else {
            label()
        }
    }

    @ViewBuilder private func guestWallet(_ wallet: CardGuestWallet, columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(wallet.title).font(.title2.bold())
            if !wallet.description.isEmpty { Text(wallet.description).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        ForEach(wallet.shelves.indices, id: \.self) { index in
            let shelf = wallet.shelves[index]
            SectionHeading(title: shelf.title)
            if shelf.tickets.isEmpty {
                if !shelf.emptyText.isEmpty { NoticeView(message: shelf.emptyText, symbol: "ticket") }
            } else {
                LazyVGrid(columns: AppLayout.columns(columns), spacing: 20) {
                    ForEach(shelf.tickets.indices, id: \.self) { ticketIndex in
                        let ticket = shelf.tickets[ticketIndex]
                        detailLink(ticket.path) {
                            Card {
                                CardPassView(pass: ticket.pass, compact: true)
                                if !ticket.title.isEmpty { Text(ticket.title).font(.headline) }
                                if !ticket.note.isEmpty { Text(ticket.note).foregroundStyle(.secondary) }
                                if !ticket.serial.isEmpty { Text(ticket.serial).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func eventRows(_ events: [CardEvent], columns: Int) -> some View {
        LazyVGrid(columns: AppLayout.columns(columns), spacing: 20) {
            ForEach(events.indices, id: \.self) { index in
                let event = events[index]
                detailLink(event.path) {
                    Card {
                        if let pass = event.pass { CardPassView(pass: pass, compact: true) }
                        if !event.chip.isEmpty { Text(event.chip).font(.caption).foregroundStyle(Color.brand) }
                        Text(event.title).font(.headline)
                        if !event.summary.isEmpty { Text(event.summary).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func eventDetail(_ page: CardPage) -> some View {
        if let pass = page.pass, active {
            CardPassView(pass: pass, verifyingEntry: !ticketVerified).frame(maxWidth: 320)
        }
        Card {
            Text(page.title).font(.title2.bold())
            if !page.chip.isEmpty { Text(page.chip).foregroundStyle(Color.brand) }
            if !page.when.isEmpty { Text(page.when) }
            if !page.summary.isEmpty { Text(page.summary).foregroundStyle(.secondary) }
            ForEach(page.timeline.indices, id: \.self) { index in
                Text(page.timeline[index]).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        Card {
            Text("我的活动券").font(.headline)
            if !page.holder.isEmpty { Text(page.holder) }
            if !page.notice.isEmpty { Text(page.notice).foregroundStyle(.secondary) }
            if let notice { Label(notice, systemImage: "checkmark.circle").font(.callout).foregroundStyle(Color.brand) }
            if page.claim {
                claimForm(page)
            } else if page.needsLogin {
                Button("登录后领取") { beginLogin(preferWeb: true) }.buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder private func claimForm(_ page: CardPage) -> some View {
        ForEach(page.claimFields.filter { !$0.hidden }) { field in
            VStack(alignment: .leading, spacing: 4) {
                let label = field.label + (field.required ? "（必填）" : "")
                Text(label).font(.subheadline)
                TextField(label, text: Binding(
                    get: { fieldValue(field) },
                    set: { fieldEdits[field.name] = String($0.prefix(field.maxLength)) }
                ))
                .textFieldStyle(.roundedBorder)
                .keyboardType(field.name == "phone" ? .phonePad : .default)
                .autocorrectionDisabled()
                .disabled(submitting)
            }
        }
        if let error {
            Text(error).font(.callout).foregroundStyle(.red)
            if !ticketVerified {
                Button("确认领取状态") { Task { await load(force: true) } }
                    .disabled(loading || submitting)
            }
        } else if !page.claimError.isEmpty {
            Text(page.claimError).font(.callout).foregroundStyle(.red)
        }
        if !page.unsupportedClaimFields.isEmpty {
            Text("此活动包含当前版本未支持的报名字段，请前往 Card 网站领取。")
                .font(.callout).foregroundStyle(.secondary)
            if let url = CardRoute.url(path) { Link("打开活动原页", destination: url) }
        }
        Button(submitting ? "正在领取…" : "领取活动券") { Task { await claim(page) } }
            .buttonStyle(.borderedProminent)
            .disabled(submitting || loading || !canClaim(page))
    }

    private func fieldValue(_ field: CardClaimField) -> String {
        field.hidden ? field.value : fieldEdits[field.name] ?? field.value
    }

    private func canClaim(_ page: CardPage) -> Bool {
        ticketVerified && page.claim && page.unsupportedClaimFields.isEmpty &&
            page.claimFields.allSatisfy { !$0.required || !fieldValue($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func display(_ result: CardPage, cached: Bool = false) {
        page = result
        displayedRevision = CardClient.shared.contentRevision
        usingCachedCopy = cached
        accessIssue = nil
        error = nil
        ticketVerified = isEventDetail && !cached
        let names = Set(result.claimFields.filter { !$0.hidden }.map(\.name))
        fieldEdits = fieldEdits.filter { names.contains($0.key) }
    }

    private func beginLogin(preferWeb: Bool = false) {
        clearDisplay()
        preferWebLogin = preferWeb
        showLogin = true
    }

    private func clearDisplay() {
        request = UUID()
        displayedRevision = nil
        page = nil
        usingCachedCopy = false
        ticketVerified = false
        loading = false
        error = nil
        accessIssue = nil
        notice = nil
        fieldEdits.removeAll()
    }

    private func isCurrent(_ token: UUID) -> Bool {
        token == request && session == CardClient.shared.loginRevision && active && !Task.isCancelled
    }

    private func load(force: Bool = false) async {
        guard active, !submitting else { return }
        let token = UUID()
        request = token
        ticketVerified = false
        loading = true
        defer { if request == token { loading = false } }
        do {
            let result = try await CardClient.shared.load(path, force: force)
            guard isCurrent(token) else { return }
            display(result.page, cached: result.usingCachedCopy)
        } catch is CancellationError {
        } catch {
            guard isCurrent(token) else { return }
            showFailure(error, keepForm: false)
        }
    }

    private func claim(_ current: CardPage) async {
        guard active, !loading, !submitting, canClaim(current) else { return }
        let token = UUID()
        request = token
        submitting = true
        error = nil
        notice = nil
        defer {
            submitting = false
            if isCurrent(token) { displayedRevision = CardClient.shared.contentRevision }
            if request != token, active, session == CardClient.shared.loginRevision {
                Task { await load(force: true) }
            }
        }
        do {
            var fields = [String: String]()
            for field in current.claimFields { fields[field.name] = fieldValue(field) }
            let result = try await CardClient.shared.claim(path, fields: fields, expectedLogin: session)
            guard isCurrent(token) else { return }
            display(result)
            notice = result.pass?.state == "valid" ? "活动券已领取" : "已更新活动券状态"
        } catch is CancellationError {
        } catch {
            guard isCurrent(token) else { return }
            await confirmAfterClaimFailure(error, token: token)
        }
    }

    private func confirmAfterClaimFailure(_ failure: Error, token: UUID) async {
        showFailure(failure, keepForm: true)
        guard accessIssue == nil else { return }
        do {
            // The POST may have succeeded before the response was lost.
            let result = try await CardClient.shared.load(path, force: true)
            guard isCurrent(token) else { return }
            display(result.page)
            if result.page.claimConfirmed {
                notice = "已确认活动券状态"
            } else {
                error = failure.localizedDescription
            }
        } catch is CancellationError {
        } catch {
            guard isCurrent(token) else { return }
            showFailure(error, keepForm: true)
            if accessIssue == nil {
                self.error = failure.localizedDescription + "。领取结果尚未确认，请刷新活动状态后再试。"
            }
        }
    }

    private func showFailure(_ failure: Error, keepForm: Bool) {
        if let failure = failure as? CardError {
            switch failure {
            case .login, .accessDenied: accessIssue = failure
            default: accessIssue = nil
            }
        } else {
            accessIssue = nil
        }
        if accessIssue != nil || !keepForm { page = nil }
        if accessIssue != nil { fieldEdits.removeAll() }
        ticketVerified = false
        usingCachedCopy = false
        notice = nil
        error = failure.localizedDescription
    }
}
