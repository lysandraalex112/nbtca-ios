import SwiftUI
import WebKit
import AVFoundation

struct CardPassView: View {
    let pass: CardPass?
    var compact = false
    var verifyingEntry = false
    @State private var reveal = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            VStack(spacing: width * 0.05) {
                Capsule().fill(.gray.opacity(0.5)).frame(width: width * 0.2,height: width * 0.025)
                HStack { Text("NBTCA EVENT PASS").bold(); Spacer(); Text(pass?.date ?? "PREVIEW") }
                    .font(.system(size: width * 0.027))
                CardVideoWord(word: pass?.word ?? "CARD", animate: !compact && !reduceMotion && scenePhase == .active)
                    .frame(height: width * 0.35)
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pass?.name ?? "你的名字").font(.system(size: width * 0.065, weight: .bold)).lineLimit(1)
                        Text(pass?.title ?? "活动通行证 · 样式预览").font(.system(size: width * 0.032)).foregroundStyle(.gray).lineLimit(2)
                    }
                    Spacer()
                    Circle().stroke(AngularGradient(colors: [.cyan,.purple,.pink,.yellow,.cyan], center: .center), lineWidth: 4)
                        .frame(width: width * 0.12,height: width * 0.12)
                }
                Spacer(minLength: 0)
                HStack(alignment: .top) {
                    passDetail("VENUE",pass?.venue ?? "—",width)
                    passDetail("DATE",pass?.day ?? "—",width)
                    passDetail("TIME",pass?.time ?? "—",width)
                }
                Rectangle().fill(.gray.opacity(0.3)).frame(height: 1)
                Group {
                    if pass == nil || pass?.state == "preview" { Text("仅供预览 · 非入场凭证").foregroundStyle(.gray) }
                    else if pass?.state == "redeemed" { Text("已入场").bold().foregroundStyle(.green) }
                    else if pass?.state == "expired" { Text("活动已结束").foregroundStyle(.gray) }
                    else if let pass, pass.state == "host" {
                        VStack {
                            Text("主办券").bold()
                            if let note = pass.hostNote, !note.isEmpty {
                                Text(note).font(.system(size: width * 0.035)).multilineTextAlignment(.center)
                            }
                        }
                    }
                    else if compact && pass?.state == "valid" { Text("待入场").bold() }
                    else if verifyingEntry && pass?.state == "valid" {
                        ProgressView("正在确认入场状态…")
                    }
                    else if let pass, pass.canReveal, !compact, scenePhase == .active, reveal {
                        HStack {
                            CardQRView(svg: pass.qr).id(pass.qr).frame(width: width * 0.29,height: width * 0.29)
                                .accessibilityLabel("入场二维码")
                            Text(pass.serial).font(.system(size: width * 0.03))
                        }
                    } else if pass?.canReveal == true && !compact && scenePhase == .active {
                        Button { reveal = true } label: {
                            Text("点击揭开 · 出示入场码")
                                .font(.system(size: width * 0.035)).padding(12).frame(maxWidth: .infinity)
                                .background(LinearGradient(colors: [.cyan.opacity(0.1),.purple.opacity(0.1)], startPoint: .leading,endPoint: .trailing),in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    } else {
                        Text("入场码暂未开放").foregroundStyle(.gray)
                    }
                }.frame(height: width * 0.30).font(.system(size: width * 0.04))
            }.padding(.horizontal,width * 0.075).padding(.top,width * 0.06).padding(.bottom,width * 0.02)
                .background(Color(red:0.988,green:0.988,blue:0.98))
                .foregroundStyle(Color(red:0.09,green:0.14,blue:0.17))
                .mask(CardPassShape().fill(style: FillStyle(eoFill: true)))
                .shadow(color: .black.opacity(0.12), radius: 10,y: 5)
        }.aspectRatio(5.0 / 8.0,contentMode: .fit)
            .onChange(of: pass) { _, _ in reveal = false }
            .onChange(of: scenePhase) { _, phase in if phase != .active { reveal = false } }
    }
    private func passDetail(_ label: String,_ value: String,_ width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size:width * 0.023)).foregroundStyle(.gray)
            Text(value).font(.system(size:width * 0.03)).lineLimit(2)
        }.frame(maxWidth: .infinity,alignment: .leading)
    }
}

private struct CardPassShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect,cornerRadius: rect.width * 0.055)
        let radius = rect.width * 0.035
        path.addEllipse(in: CGRect(x:-radius,y:rect.height * 0.76 - radius,width:radius * 2,height:radius * 2))
        path.addEllipse(in: CGRect(x:rect.width - radius,y:rect.height * 0.76 - radius,width:radius * 2,height:radius * 2))
        return path
    }
}

private struct CardQRView: UIViewRepresentable {
    let svg: String
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let browser = WKWebView(frame: .zero,configuration: config)
        browser.isUserInteractionEnabled = false; browser.scrollView.isScrollEnabled = false
        let header = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>body{margin:0;padding:10%;background:white}svg{display:block;width:100%;height:auto;shape-rendering:crispEdges}</style>
        """
        browser.loadHTMLString(header + svg, baseURL: nil)
        return browser
    }
    func updateUIView(_ browser: WKWebView,context: Context) {}
    static func dismantleUIView(_ browser: WKWebView,coordinator: ()) { browser.stopLoading() }
}

private struct CardVideoWord: View {
    let word: String
    let animate: Bool
    @State private var visible = false
    var body: some View {
        Group {
            if animate && visible { CardLoopingVideo() }
            else { LinearGradient(colors: [.cyan,.purple,.pink],startPoint: .topLeading,endPoint: .bottomTrailing) }
        }.mask(Text(word.isEmpty ? "NBTCA" : word.uppercased()).font(CardDisplayFont.font(size: 120)).minimumScaleFactor(0.1).lineLimit(1))
            .accessibilityLabel(word)
            .onAppear { visible = true }.onDisappear { visible = false }
    }
}

private struct CardLoopingVideo: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    final class Coordinator {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        init() {
            player.isMuted = true
            if let url = Bundle.main.url(forResource:"nbtca",withExtension:"mp4",subdirectory:"Card") ?? Bundle.main.url(forResource:"nbtca",withExtension:"mp4") {
                looper = AVPlayerLooper(player:player,templateItem:AVPlayerItem(url:url))
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context:Context) -> Surface {
        let surface = Surface(); surface.playerLayer.player = context.coordinator.player
        surface.playerLayer.videoGravity = .resizeAspectFill; context.coordinator.player.play(); return surface
    }
    func updateUIView(_ view:Surface,context:Context) { }
    static func dismantleUIView(_ view:Surface,coordinator:Coordinator) {
        coordinator.player.pause(); coordinator.looper?.disableLooping(); coordinator.player.removeAllItems(); view.playerLayer.player = nil
    }
}
