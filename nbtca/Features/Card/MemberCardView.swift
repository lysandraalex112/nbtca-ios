import SwiftUI
import CoreText

struct MemberCardView: View {
    let card: MemberCard
    var compact = false
    var backgroundPreview: UIImage? = nil
    var portraitPreview: UIImage? = nil
    @State private var flipped = false
    @State private var tilt = CGSize.zero
    private var tint: Color { Color(hue: min(360, max(0, card.hue)) / 360, saturation: 0.72, brightness: 0.65) }
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                LinearGradient(colors: [tint, Color(red: 0.03, green: 0.11, blue: 0.20)], startPoint: .top, endPoint: .bottom)
                front(width).opacity(flipped ? 0 : 1)
                    .rotation3DEffect(.degrees(flipped ? 180 : 0),axis:(x:0,y:1,z:0),perspective:0.4)
                back(width).opacity(flipped ? 1 : 0)
                    .rotation3DEffect(.degrees(flipped ? 0 : -180),axis:(x:0,y:1,z:0),perspective:0.4)
                LinearGradient(colors: [.clear, .cyan.opacity(0.07), .purple.opacity(0.05), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                if tilt != .zero {
                    RadialGradient(colors: [.white.opacity(0.2), .clear], center: UnitPoint(x: 0.5 + tilt.width * 0.4, y: 0.5 + tilt.height * 0.4), startRadius: 0, endRadius: width)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: width * 0.07))
            .shadow(color: tint.opacity(0.22), radius: compact ? 5 : 15, y: 8)
            .rotation3DEffect(.degrees(tilt.height * -9), axis: (x: 1,y: 0,z: 0))
            .rotation3DEffect(.degrees(tilt.width * 11), axis: (x: 0,y: 1,z: 0))
            .gesture(TapGesture().onEnded { withAnimation(.easeInOut(duration: 0.25)) { flipped.toggle() } }, including: compact ? .none : .all)
            .gesture(DragGesture(minimumDistance: 6).onChanged { value in
                guard !compact else { return }
                tilt = CGSize(width: min(1,max(-1,value.location.x / width * 2 - 1)), height: min(1,max(-1,value.location.y / (width * 1.4) * 2 - 1)))
            }.onEnded { _ in withAnimation(.spring()) { tilt = .zero } }, including: compact ? .none : .all)
        }.aspectRatio(5.0 / 7.0, contentMode: .fit)
            .accessibilityElement(children: .combine)
            .accessibilityLabel([card.name,card.section,card.role].filter { !$0.isEmpty }.joined(separator: "，"))
            .accessibilityAction(named: "点击翻面") { flipped.toggle() }
    }
    private func front(_ width: CGFloat) -> some View {
        ZStack {
            CardImage(path: card.background, preview: backgroundPreview)
            VStack {
                Text((card.word.isEmpty ? card.alias : card.word).uppercased())
                    .font(CardDisplayFont.font(size: width * 0.35)).minimumScaleFactor(0.15).lineLimit(1)
                    .padding(.top, width * 0.15).padding(.horizontal, width * 0.04)
                Spacer()
            }
            if !card.portrait.isEmpty || portraitPreview != nil { CardImage(path: card.portrait, preview: portraitPreview) }
            else { Image("CardLogo").resizable().scaledToFit().opacity(0.85).frame(width: width * 0.8).offset(y: width * 0.2) }
            LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: tint.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack {
                HStack { Text("NBTCA"); Spacer(); Text("SINCE " + card.joined) }.font(CardDisplayFont.font(size: width * 0.047))
                Spacer()
                Rectangle().fill(.white.opacity(0.7)).frame(width: width * 0.1, height: 1)
                Text(card.name).font(.system(size: width * 0.076, weight: .semibold)).lineLimit(2)
                Text([card.section,card.role].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: width * 0.04)).opacity(0.85).lineLimit(1)
            }.padding(width * 0.06)
        }.foregroundStyle(.white)
    }
    private func back(_ width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: width * 0.035) {
            Image("CardLogo").resizable().scaledToFit().frame(height: width * 0.45).frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            ForEach(Array([[("代号",card.alias),("入会",card.joined)],[("部门",card.section),("身份",card.role)]].enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top) {
                    ForEach(row, id: \.0) { label, value in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(label).font(.system(size: width * 0.035)).opacity(0.6)
                            Text(value.isEmpty ? "—" : value).font(.system(size: width * 0.048, weight: .bold)).lineLimit(2)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if !card.github.isEmpty {
                Text("GITHUB").font(.system(size: width * 0.035)).opacity(0.6)
                Text("@" + card.github).font(.system(size: width * 0.045)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Divider().overlay(.white.opacity(0.2))
            Text(card.motto.isEmpty ? "To be at the intersection of technology and liberal arts." : card.motto).font(.system(size: width * 0.04)).lineLimit(3)
            Text("浙大宁波理工学院计算机协会").font(.system(size: width * 0.032)).opacity(0.6)
        }.padding(width * 0.08).foregroundStyle(.white)
    }
}

struct CardImage: View {
    let path: String
    var preview: UIImage? = nil
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { geometry in
            if let image = preview ?? image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
        }.task(id: path + CardClient.shared.mediaRevision.uuidString) {
            image = nil
            guard preview == nil, !path.isEmpty else { return }
            if let data = try? await CardClient.shared.image(CardRoute.thumbnail(path)), !Task.isCancelled { image = UIImage(data: data) }
            if let data = try? await CardClient.shared.image(path), !Task.isCancelled { image = UIImage(data: data) }
        }
    }
}

enum CardDisplayFont {
    private static let name: String? = {
        guard let url = Bundle.main.url(forResource: "card_display", withExtension: "ttf", subdirectory: "Card") ?? Bundle.main.url(forResource: "card_display", withExtension: "ttf") else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        return descriptors?.first.flatMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    }()
    static func font(size: CGFloat) -> Font { name.map { .custom($0, fixedSize: size) } ?? .system(size: size,weight: .black) }
}
