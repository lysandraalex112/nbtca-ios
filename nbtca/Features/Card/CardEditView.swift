import SwiftUI
import PhotosUI

struct CardEditView: View {
    let card: MemberCard
    private let swatchHues: [Int]
    @State private var savedFields: [String:String]
    @State private var loginRevision: UUID
    let saved: (CardPage) -> Void
    @State private var fields: [String:String]
    @State private var background: Data?
    @State private var portrait: Data?
    @State private var backgroundPhoto: PhotosPickerItem?
    @State private var portraitPhoto: PhotosPickerItem?
    @State private var crop: CropSource?
    @State private var busy = false
    @State private var needsReload = false
    @State private var error: String?
    @State private var discard = false
    @Environment(\.dismiss) private var dismiss
    private struct CropSource: Identifiable { let id = UUID(); let data: Data; let kind: String }
    init(card:MemberCard,initial:[String:String],swatchHues:[Int],saved:@escaping (CardPage)->Void) {
        self.card = card; self.saved = saved
        self.swatchHues = swatchHues.isEmpty ? [212,248,280,320,350,18,42,140,172,196] : swatchHues
        _savedFields = State(initialValue: initial)
        _loginRevision = State(initialValue: CardClient.shared.loginRevision)
        _fields = State(initialValue:initial)
    }
    private var dirty: Bool { fields != savedFields || background != nil || portrait != nil }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:20) {
                    MemberCardView(card:card.editing(fields),backgroundPreview:background.flatMap { UIImage(data:$0) },portraitPreview:portrait.flatMap { UIImage(data:$0) })
                        .frame(maxWidth:230).frame(maxWidth:.infinity)
                    Text("实时预览 · 点击翻面").font(.caption).foregroundStyle(.secondary)
                    if let error { Text(error).foregroundStyle(.red) }
                    Card {
                        Text("图片").font(.headline)
                        HStack {
                            PhotosPicker(selection:$backgroundPhoto,matching:.images) { Text("更换背景") }
                            Spacer()
                            PhotosPicker(selection:$portraitPhoto,matching:.images) { Text("更换人像") }
                        }.buttonStyle(.bordered)
                        Text("背景推荐竖图；人像推荐透明 PNG。选择后先预览，保存时上传。").font(.caption).foregroundStyle(.secondary)
                    }
                    Card {
                        Text("主色调").font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 36))]) {
                            ForEach(swatchHues,id:\.self) { hue in
                                Button { fields["hue"] = String(hue) } label: {
                                    Circle().fill(Color(hue:Double(hue)/360,saturation:0.7,brightness:0.85)).frame(width:22,height:22)
                                        .overlay(Circle().stroke(fields["hue"] == String(hue) ? Color.primary : .clear,lineWidth:2))
                                        .frame(minWidth: 36, minHeight: 36)
                                }.buttonStyle(.plain).accessibilityLabel("色相 \(hue)")
                                    .accessibilityAddTraits(fields["hue"] == String(hue) ? .isSelected : [])
                            }
                        }
                        Slider(value:Binding(get:{Double(fields["hue"] ?? "") ?? card.hue},set:{fields["hue"] = String(Int($0))}),in:0...360).accessibilityLabel("主色调")
                    }
                    Card {
                        Text("卡面资料").font(.headline)
                        field("word","卡面大字",12); field("motto","个性签名",40)
                        field("section","部门",12); field("role","身份",12)
                        field("joined","入会年份",4); field("github","GitHub",39)
                    }
                }.pageContent(maxWidth:640)
            }.background(Color.canvas).navigationTitle("装扮卡片").navigationBarTitleDisplayMode(.inline)
                .disabled(busy)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("返回") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
                    ToolbarItem(placement:.confirmationAction) {
                        Button(busy ? "处理中…" : (needsReload && !dirty ? "重新加载" : "保存卡片")) { Task { await save() } }
                            .disabled(busy || (!dirty && !needsReload))
                    }
                }
                .confirmationDialog("放弃未保存的修改？",isPresented:$discard,titleVisibility:.visible) {
                    Button("放弃",role:.destructive) { dismiss() }; Button("继续编辑",role:.cancel) { }
                }
                .sheet(item:$crop) { source in
                    CardCropView(data:source.data,kind:source.kind) { data in
                        if source.kind == "background" { background = data } else { portrait = data }
                        crop = nil
                    }
                }
                .onChange(of:backgroundPhoto) { _,item in selectPhoto(item,kind:"background") }
                .onChange(of:portraitPhoto) { _,item in selectPhoto(item,kind:"portrait") }

        }.presentationSizing(.page).interactiveDismissDisabled(dirty || busy)
    }
    private func field(_ key:String,_ title:String,_ limit:Int) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title,text:Binding(get:{fields[key] ?? ""},set:{fields[key] = String($0.prefix(limit))}))
                .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }
    private func selectPhoto(_ item:PhotosPickerItem?,kind:String) {
        guard let item, !busy else { return }; busy = true
        Task {
            defer { busy = false; backgroundPhoto = nil; portraitPhoto = nil }
            do {
                guard let data = try await item.loadTransferable(type:Data.self) else { throw PhotoProcessingError.invalidImage }
                let prepared = try await Task.detached(priority:.userInitiated) { try CardMediaProcessor.prepare(data) }.value
                crop = CropSource(data:prepared,kind:kind)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func save() async {
        guard !busy else { return }
        guard let year = Int(fields["joined"] ?? ""), (2000...Calendar.current.component(.year,from:Date())).contains(year) else { error = "请输入有效的入会年份"; return }
        busy = true; error = nil; defer { busy = false }
        do {
            let client = CardClient.shared
            guard client.loginRevision == loginRevision else { dismiss(); return }
            var result: CardPage?
            if fields != savedFields {
                result = try await client.saveProfile(fields: fields, expectedLogin: loginRevision)
                savedFields = fields
            }
            for (kind,data) in [("background",background),("portrait",portrait)] {
                if let data {
                    let (full,thumb) = try await Task.detached(priority:.userInitiated) { try CardMediaProcessor.upload(data) }.value
                    try await client.upload(kind:kind,full:full,thumbnail:thumb,expectedLogin:loginRevision)
                    if kind == "background" { background = nil } else { portrait = nil }
                    needsReload = true
                    result = nil
                }
            }
            let updated: CardPage
            if let result { updated = result }
            else { updated = try await client.page("/me", force: true) }
            guard client.loginRevision == loginRevision else { dismiss(); return }
            saved(updated); dismiss()
        } catch {
            self.error = needsReload && !dirty
                ? "卡片已保存，重新加载失败。\(error.localizedDescription)"
                : "保存未完成：\(error.localizedDescription)"
        }
    }
}

private struct CardCropView: View {
    let data:Data
    let kind:String
    let completed:(Data)->Void
    @State private var current:Data
    @State private var image:UIImage?
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @State private var dragStart = CGSize.zero
    @State private var zoomStart = 1.0
    @State private var viewport = CGSize.zero
    @State private var busy = false
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    init(data:Data,kind:String,completed:@escaping (Data)->Void) { self.data = data; self.kind = kind; self.completed = completed; _current = State(initialValue:data); _image = State(initialValue:UIImage(data:data)) }
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                Text("拖动调整位置，双指缩放 · 5:7 卡片比例").font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red) }
                cropPreview
                HStack {
                    Text("缩放")
                    Slider(value:Binding(get:{zoom},set:{zoom = $0; zoomStart = $0; pan = .zero; dragStart = .zero}),in:1...4)
                    Button("旋转") {
                        busy = true; let source = current
                        Task {
                            defer { busy = false }
                            do { current = try await Task.detached { try CardMediaProcessor.rotate(source) }.value; zoom = 1; zoomStart = 1; pan = .zero; dragStart = .zero }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
                Text("确认后返回卡面预览，保存卡片时才上传").font(.caption).foregroundStyle(.secondary)
            }.padding(20).disabled(busy).onChange(of:current) { _,data in image = UIImage(data:data) }.navigationTitle(kind == "background" ? "裁切背景" : "裁切人像").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消裁切") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement:.confirmationAction) { Button(busy ? "正在处理…" : "使用裁切结果") { crop() }.disabled(busy || image == nil) }
                }
        }.interactiveDismissDisabled(busy)
    }

    private var cropPreview: some View {
        GeometryReader { available in
            let width = min(available.size.width, available.size.height / 1.4)
            let size = CGSize(width: width, height: width * 1.4)
            if let image {
                cropCanvas(image, size: size)
                    .gesture(cropDrag(imageSize: image.size, size: size))
                    .simultaneousGesture(
                        MagnifyGesture()
                            .onChanged { zoom = min(4, max(1, zoomStart * Double($0.magnification))) }
                            .onEnded { _ in zoomStart = zoom }
                    )
                    .onAppear { viewport = size }
                    .onChange(of: available.size) { _, _ in
                        viewport = size
                        pan = .zero
                        dragStart = .zero
                    }
                    .position(x: available.size.width / 2, y: available.size.height / 2)
            }
        }
    }

    private func cropCanvas(_ image: UIImage, size: CGSize) -> some View {
        let geometry = cropGeometry(imageSize: image.size, size: size)
        let scale = CGFloat(geometry.scale)
        return ZStack(alignment: .topLeading) {
            Color.gray.opacity(0.2)
            Image(uiImage: image).resizable()
                .frame(width: image.size.width * scale, height: image.size.height * scale)
                .offset(x: -CGFloat(geometry.x) * scale, y: -CGFloat(geometry.y) * scale)
            Path { path in
                for index in 1...2 {
                    let x = size.width * CGFloat(index) / 3
                    let y = size.height * CGFloat(index) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
            }.stroke(.white.opacity(0.7), lineWidth: 1)
        }.frame(width: size.width, height: size.height).clipped().contentShape(Rectangle())
    }

    private func cropDrag(imageSize: CGSize, size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                pan = CGSize(width: dragStart.width + value.translation.width,
                             height: dragStart.height + value.translation.height)
            }
            .onEnded { _ in
                let geometry = cropGeometry(imageSize: imageSize, size: size)
                let scale = CGFloat(geometry.scale)
                let x = (imageSize.width * scale - size.width) / 2 - CGFloat(geometry.x) * scale
                let y = (imageSize.height * scale - size.height) / 2 - CGFloat(geometry.y) * scale
                pan = CGSize(width: x, height: y)
                dragStart = pan
            }
    }

    private func cropGeometry(imageSize: CGSize, size: CGSize) -> CardCropGeometry {
        CardCropGeometry(imageWidth: imageSize.width, imageHeight: imageSize.height,
                         viewWidth: size.width, viewHeight: size.height, zoom: zoom,
                         panX: pan.width, panY: pan.height)
    }

    private func crop() {
        guard let image, viewport.width > 0, viewport.height > 0 else { return }
        let g = cropGeometry(imageSize: image.size, size: viewport)
        let source = current; busy = true
        Task {
            defer { busy = false }
            do { completed(try await Task.detached { try CardMediaProcessor.crop(source,geometry:g) }.value) }
            catch { self.error = error.localizedDescription }
        }
    }
}
