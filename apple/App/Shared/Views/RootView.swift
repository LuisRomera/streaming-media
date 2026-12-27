import DesignSystem
import SwiftUI

/// What every app shows: setup, sign in or the content, with the full screen players on top.
struct RootView<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var nav = nav
        let covered = nav.showsPlayer || nav.viewer != nil || nav.slideshow != nil || app.video != nil
        ZStack {
            switch app.phase {
            case .setup: NavigationStack { ServerForm(isFirst: true) }.id("setup")
            case .signIn: SignInView()
            case .ready:
                content
                    #if os(tvOS)
                    // Lets the focus move to what is on top.
                    .disabled(covered)
                    #endif
                    .accessibilityHidden(covered)
                if nav.showsPlayer { NowPlayingView().transition(.move(edge: .bottom)).zIndex(1) }
                if let viewer = nav.viewer { PhotoScreen(viewer: viewer).id(viewer.id).transition(.opacity).zIndex(2) }
                if let show = nav.slideshow { SlideshowScreen(show: show).transition(.opacity).zIndex(3) }
                if let video = app.video { VideoScreen(session: video).id(ObjectIdentifier(video)).transition(.opacity).zIndex(4) }
            }
            ToastOverlay().zIndex(5)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.spring, value: nav.showsPlayer)
        .animation(.easeInOut(duration: 0.22), value: nav.viewer?.id)
        .animation(.easeInOut(duration: 0.3), value: nav.slideshow == nil)
        .animation(.easeInOut(duration: 0.22), value: app.video == nil)
        .environment(\.imagePipeline, app.images)
        .tint(Theme.accent)
        .sheet(item: $nav.sheet) { sheet in
            Group {
                switch sheet {
                case .addToPlaylist(let tracks): AddToPlaylistView(tracks: tracks)
                case .addToAlbum(let ids): AddToAlbumView(ids: ids)
                #if os(tvOS)
                case .shareAlbum, .edit, .upload: EmptyView()
                #else
                case .shareAlbum(let album): ShareAlbumView(album: album)
                case .edit(let target): DetailsEditor(target: target)
                case .upload(let kind): UploadView(kind: kind)
                #endif
                case .server: NavigationStack { ServerForm() }
                }
            }
            .environment(\.imagePipeline, app.images)
        }
        .onChange(of: phase, initial: true) { _, phase in
            #if os(macOS)
            // A window behind others is still in use.
            app.setActive(true)
            #else
            app.setActive(phase != .background)
            #endif
        }
        .onChange(of: app.serverID) { nav.reset() }
        .preferredColorScheme(scheme)
    }
    @AppStorage("appearance") private var appearance = Appearance.dark
    private var scheme: ColorScheme? { switch appearance { case .dark: .dark; case .light: .light; case .system: nil } }
}

/// Dark unless the person prefers otherwise.
enum Appearance: String, CaseIterable, Identifiable {
    case dark = "Dark", light = "Light", system = "Automatic"
    var id: String { rawValue }
}
