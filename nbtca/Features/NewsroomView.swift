import SwiftUI

struct NewsroomView: View {
    @State private var store = NewsroomStore.shared
    @State private var category = "全部"
    @State private var search = ""
    @State private var pagingGestureWidth: CGFloat?
    private var categories: [String] {
        ["全部"] + (store.feed?.categories ?? []).filter { $0 != "全部" }
    }
    private func articles(in category: String) -> [NewsArticle] {
        (store.feed?.all ?? []).filter {
            (category == "全部" || $0.category == category || $0.tags.contains(category)) &&
            (search.isEmpty || ($0.title + $0.summary).localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        AdaptivePage { columnCount in
            VStack(spacing: 0) {
                UpcomingCourseBanner()
                categoryTabs
                articlePager(columnCount: columnCount)
            }
        }
        .background(Color.canvas).navigationTitle("拔电关机")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索资讯")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新", systemImage: "arrow.clockwise") {
                    Task { await store.refresh(baseURL: NbtcaEndpoints.rss) }
                }.disabled(store.loading)
            }
        }
        .task(id: NbtcaEndpoints.rss) {
            await store.loadIfNeeded(baseURL: NbtcaEndpoints.rss)
        }
    }

    private var categoryTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(categories, id: \.self) { item in
                        Button {
                            withAnimation(.easeInOut(duration: 0.22)) { category = item }
                        } label: {
                            Text(item).font(.subheadline.weight(.medium))
                                .padding(.horizontal, 18).padding(.vertical, 9)
                                .background(category == item ? Color.brand : Color.card, in: Capsule())
                                .foregroundStyle(category == item ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(category == item ? .isSelected : [])
                        .id(item)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 10)
            }
            .clipped()
            .fixedSize(horizontal: false, vertical: true)
            .onScrollGeometryChange(for: CGFloat.self, of: \.containerSize.width) { _, _ in
                proxy.scrollTo(category, anchor: .center)
            }
            .onChange(of: category) { _, selected in
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo(selected, anchor: .center)
                }
            }
        }.frame(maxWidth: AppLayout.gridMaxWidth).frame(maxWidth: .infinity)
    }

    private func articlePager(columnCount: Int) -> some View {
        GeometryReader { viewport in
            let pageWidth = viewport.size.width
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(categories, id: \.self) { item in
                            articlePage(for: item, columnCount: columnCount, viewportWidth: pageWidth)
                                .frame(width: pageWidth, height: viewport.size.height)
                                .id(item)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .onScrollGeometryChange(for: CGFloat.self, of: \.containerSize.width) { _, _ in
                    pagingGestureWidth = nil
                    proxy.scrollTo(category, anchor: .leading)
                }
                .onScrollPhaseChange { _, phase, context in
                    let geometry = context.geometry
                    if phase == .interacting {
                        pagingGestureWidth = pageWidth
                    } else if phase == .idle {
                        // Resizing can end a swipe while the old offset still points into a different page.
                        defer { pagingGestureWidth = nil }
                        guard pageWidth > 0, pagingGestureWidth == pageWidth else { return }
                        let offset = geometry.contentOffset.x + geometry.contentInsets.leading
                        let index = Int((offset / pageWidth).rounded())
                        if categories.indices.contains(index) {
                            category = categories[index]
                        }
                    }
                }
                .onChange(of: category) { _, selected in
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(selected, anchor: .leading)
                    }
                }
                .onChange(of: categories) { previous, updated in
                    guard let index = updated.firstIndex(of: category) else {
                        category = "全部"
                        return
                    }
                    if previous.firstIndex(of: category) != index {
                        proxy.scrollTo(category, anchor: .leading)
                    }
                }
                .clipped()
            }
        }
    }

    private func articlePage(for category: String, columnCount: Int, viewportWidth: CGFloat) -> some View {
        let pageArticles = articles(in: category)
        let featuredIDs = Set(store.feed?.featured.map(\.id) ?? [])
        let featured = pageArticles.filter { featuredIDs.contains($0.id) }
        let recent = pageArticles.filter { !featuredIDs.contains($0.id) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if store.cached {
                    HStack {
                        Label("上次加载的资讯", systemImage: "internaldrive")
                        Spacer()
                        if let date = store.savedAt { Text(AppDate.display(date)) }
                        if store.loading { ProgressView().controlSize(.small) }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                if let error = store.error {
                    NoticeView(message: store.cached ? "正在展示上次加载的内容。\(error)" : error)
                    Button("重新加载") { Task { await store.refresh(baseURL: NbtcaEndpoints.rss) } }.buttonStyle(.bordered)
                }
                if let feed = store.feed, !feed.all.isEmpty {
                    if !featured.isEmpty {
                        SectionHeading(title: "精选")
                        if let lead = featured.first, search.isEmpty {
                            articleLink(lead, prominent: true).frame(maxWidth: 760)
                            articleGrid(Array(featured.dropFirst()), columns: columnCount)
                        } else {
                            articleGrid(featured, columns: columnCount)
                        }
                    }
                    if !recent.isEmpty {
                        SectionHeading(title: "最新文章", detail: "\(recent.count) 篇内容")
                        articleGrid(recent, columns: columnCount)
                    }
                    if pageArticles.isEmpty { ContentUnavailableView.search(text: search) }
                } else if store.loading {
                    ProgressView("正在获取资讯…").frame(maxWidth: .infinity).padding(50)
                } else if store.error == nil {
                    ContentUnavailableView("暂无资讯", systemImage: "newspaper")
                }
            }.pageContent(maxWidth: AppLayout.gridMaxWidth, viewportWidth: viewportWidth)
        }
    }

    private func articleGrid(_ articles: [NewsArticle], columns: Int) -> some View {
        LazyVGrid(columns: AppLayout.columns(columns), alignment: .leading, spacing: 12) {
            ForEach(articles) { article in articleLink(article) }
        }
    }

    private func articleLink(_ article: NewsArticle, prominent: Bool = false) -> some View {
        NavigationLink { ArticleDetailView(article: article) } label: {
            ArticleCard(article: article, prominent: prominent, coverSource: store.coverSources[article.id] ?? article.coverURL)
        }.buttonStyle(.plain)
    }
}

private struct ArticleCard: View {
    let article: NewsArticle
    let prominent: Bool
    let coverSource: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if prominent {
                RemoteImage(source: coverSource, useKingfisher: true).aspectRatio(16.0 / 9, contentMode: .fit)
            }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(article.category.uppercased()).font(.caption2.bold()).tracking(1).foregroundStyle(Color.brand)
                    Text(article.title).font(prominent ? .title3.bold() : .headline).foregroundStyle(.primary).lineLimit(3)
                    if prominent && !article.summary.isEmpty { Text(article.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    Text(article.published + " · " + article.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if !prominent {
                    RemoteImage(source: coverSource, useKingfisher: true)
                        .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }.padding(prominent ? 20 : 14)
        }.background(Color.card, in: RoundedRectangle(cornerRadius: 22)).clipShape(RoundedRectangle(cornerRadius: 22))
    }
}

struct ArticleDetailView: View {
    @State var article: NewsArticle
    @State private var document: String?
    @State private var loading = false
    @State private var error: String?
    @State private var readerID = UUID()
    @State private var cachedAt: Date?
    private struct Snapshot: Codable { let article: NewsArticle; let html: String?; let savedAt: Date }
    private var cacheKey: String { NbtcaEndpoints.rss + "|" + article.id + "|" + article.articleURL }
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 17
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    var body: some View {
        Group {
            if let document {
                VStack(spacing: 0) {
                    if let cachedAt {
                        Text("已保存的正文 · " + AppDate.display(cachedAt)).font(.caption).foregroundStyle(.secondary).padding(8)
                    }
                    if let error { NoticeView(message: error).padding(.horizontal) }
                    ArticleReaderView(document: document, fontSize: fontSize, dark: colorScheme == .dark,
                        openLink: { openURL($0) }, failure: { error = $0; self.document = nil })
                        .id(readerID)
                }
            } else if loading {
                ProgressView("正在加载正文…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 18) {
                    if let error { LoadFailure(message: error) { Task { await load() } } }
                    ExternalLink(title: "在官网阅读原文", url: article.articleURL)
                }.pageContent(maxWidth: 760)
            }
        }.background(Color.canvas).navigationTitle("文章").navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                Button("更新正文", systemImage: "arrow.clockwise") { Task { await load(refresh: true) } }.disabled(loading)
                if let url = URL(string: article.articleURL), ["https", "http"].contains(url.scheme) { ShareLink(item: url) }
            }.task { if document == nil { await load() } }
    }
    private func load(refresh: Bool = false) async {
        guard !loading else { return }
        loading = true; error = nil
        let key = cacheKey
        defer { loading = false }
        if !refresh, let data = await ArticleCache.shared.read(key),
           let saved = try? JSONDecoder().decode(Snapshot.self, from: data), saved.article.id == article.id {
            do {
                document = try ArticleReaderView.document(article: saved.article, originalHTML: saved.html)
                cachedAt = saved.savedAt; readerID = UUID(); return
            } catch { /* Fetch a fresh copy if a cached document cannot render. */ }
        }
        // RSS supplies metadata; the original page supplies the complete structured body.
        let original: String?
        do { original = try await ArticlePage.fetch(article.articleURL) }
        catch is CancellationError { return }
        catch { original = nil; self.error = error.localizedDescription }
        if original == nil && article.markdown.isEmpty {
            if document != nil { error = "正文更新失败，正在显示已保存的内容" }
            else if error == nil { error = "文章加载失败，请检查网络后重试" }
            return
        }
        guard !Task.isCancelled else { return }
        do {
            document = try ArticleReaderView.document(article: article, originalHTML: original)
            readerID = UUID(); error = nil; cachedAt = nil
            if original != nil || !article.markdown.isEmpty {
                let saved = Snapshot(article: article, html: original, savedAt: Date())
                if let data = try? JSONEncoder().encode(saved) { await ArticleCache.shared.write(data, key: key) }
            }
        } catch { self.error = error.localizedDescription }
    }
}

private extension NewsroomStore {
    static let shared = NewsroomStore(fetchCovers: { try await PublicContent.shared.blogCovers() }) { _ in
        try await PublicContent.shared.feed()
    }
}
