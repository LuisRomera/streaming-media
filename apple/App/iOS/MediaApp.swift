import DesignSystem
import OfflineStore
import SwiftUI
import UIKit

@main
struct MediaApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var nav = Navigator()
    var body: some Scene {
        WindowGroup {
            RootView { PhoneOrPad() }
                .environment(AppModel.shared).environment(nav)
                .onOpenURL { AppModel.shared.widgets.open($0, nav) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    private var background = UIBackgroundTaskIdentifier.invalid

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Files may arrive from the watch before any screen exists.
        AppModel.shared.watch.start()
        AppModel.shared.backup.start()
        // Also when the system opens the app for a button of a widget.
        AppModel.shared.widgets.start()
        NotificationCenter.default.addObserver(self, selector: #selector(entered), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(left), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(memory), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        return true
    }

    /// The system finished downloads while the app wasn't running.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else { return completionHandler() }
        AppModel.shared.downloads.whenIdle(completionHandler)
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if connectingSceneSession.role == .carTemplateApplication {
            return UISceneConfiguration(name: "CarPlay", sessionRole: connectingSceneSession.role)
        }
        return UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { .all }

    /// Conversions and uploads aren't background transfers, so they get the time the system allows.
    @objc private func entered() {
        let app = AppModel.shared
        app.backup.schedule()
        guard app.downloads.isConverting || app.uploads.isActive || app.backup.isWorking || app.watch.isBusy, background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.left() }
    }
    @objc private func left() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
    @objc private func memory() { AppModel.shared.images.dropMemory() }
}

/// Tabs where the window is narrow, sidebar where it is wide. Changes with Split View and Stage Manager.
struct PhoneOrPad: View {
    @Environment(\.horizontalSizeClass) private var width
    var body: some View { if width == .compact { PhoneTabs() } else { PadSidebar() } }
}

struct PhoneTabs: View {
    enum Tab: Hashable, CaseIterable {
        case home, music, photos, video, more
        var place: Place { switch self { case .home: .home; case .music: .listenNow; case .photos: .photos; case .video: .movies; case .more: .settings } }
    }
    @Environment(Navigator.self) private var nav
    @Environment(AppModel.self) private var app

    var body: some View {
        let selection = Binding<Tab> { Tab.allCases.first { $0.place == nav.place } ?? .home } set: { tab in
            // Tapping the current tab goes back to its start.
            if tab.place == nav.place { nav.paths[nav.place] = [] } else { nav.place = tab.place }
        }
        TabView(selection: selection) {
            tab(.home, "Home", "house.fill") { HomeView().toolbar { SearchButton() } }
            tab(.music, "Music", "music.note") { MusicTab() }
            tab(.photos, "Photos", "photo.on.rectangle.angled") { PhotosTabView() }
            tab(.video, "Video", "film.fill") { VideoTabView().toolbar { NavigationLink(value: Route.watchlist) { Label("My List", systemImage: "bookmark") }; SearchButton() } }
            tab(.more, "More", "ellipsis") { MoreView() }
        }
        .modifier(MiniPlayerAccessory(isVisible: app.audio.hasQueue))
        .onAppear { if !Tab.allCases.contains(where: { $0.place == nav.place }) { nav.place = .home } }
    }
    private func tab(_ tab: Tab, _ name: String, _ symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        PlaceStack(place: tab.place, root: content)
            .modifier(MiniPlayerInset(isVisible: app.audio.hasQueue))
            .tabItem { Label(name, systemImage: symbol) }.tag(tab)
    }
}

/// Mini player in the place that iOS 26 has for it.
private struct MiniPlayerAccessory: ViewModifier {
    let isVisible: Bool
    func body(content: Content) -> some View {
        // Adding the modifier later would rebuild every tab and lose its state.
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isVisible) { MiniPlayer(plain: true) }.tabBarMinimizeBehavior(.onScrollDown)
        } else if #available(iOS 26, *) {
            content.tabViewBottomAccessory { MiniPlayer(plain: true) }.tabBarMinimizeBehavior(.onScrollDown)
        } else { content }
    }
}
/// The same above the tab bar in earlier versions.
private struct MiniPlayerInset: ViewModifier {
    let isVisible: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content } else { content.safeAreaInset(edge: .bottom) { if isVisible { MiniPlayer() } } }
    }
}

struct SearchButton: View {
    var body: some View { NavigationLink(value: Route.search) { Label("Search", systemImage: "magnifyingglass") } }
}

struct MusicTab: View {
    private enum Page: String, CaseIterable { case listen = "Listen Now", radio = "Radio", library = "Library" }
    @State private var page = Page.listen
    var body: some View {
        Group { switch page { case .listen: ListenNowView(); case .radio: RadioView(); case .library: MusicLibraryView() } }
            .navigationTitle(page.rawValue)
            .toolbar {
                ToolbarItem(placement: .principal) { Picker("Section", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).fixedSize() }
                ToolbarItem(placement: .primaryAction) { SearchButton() }
            }
    }
}

struct MoreView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        List {
            Section { StatusLabel() }
            Section {
                Button { nav.sheet = .upload(.photos) } label: { TileLabel("Upload", "square.and.arrow.up.fill", .pink) }.foregroundStyle(.primary).disabled(app.isOffline)
                row("Files", "externaldrive.fill", .blue, .files(path: nil))
                row("Trash", "trash.fill", .red, .trash)
                row("Downloads", "arrow.down", .green, .downloads)
                row("Watch Sync", "applewatch", .indigo, .watchSync)
                row("Photo Backup", "arrow.up", .teal, .photoBackup)
            }
            Section { row("Libraries", "books.vertical.fill", .orange, .libraries); row("Storage", "internaldrive.fill", .gray, .storage); row("Settings", "gear", .gray, .settings) }
        }
        .navigationTitle("More")
    }
    private func row(_ name: String, _ symbol: String, _ color: Color, _ route: Route) -> some View { NavigationLink(value: route) { TileLabel(name, symbol, color) } }
}

struct PadSidebar: View {
    @Environment(Navigator.self) private var nav
    @Environment(AppModel.self) private var app
    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Place?> { nav.place } set: { if let p = $0 { nav.place = p } }) {
                rows([.home, .search])
                Section("Video") { rows(Place.video) }
                Section("Music") { rows(Place.music) }
                Section("Photos") { rows(Place.photo) }
                Section("Server & Device") { rows(Place.device) }
            }
            .navigationTitle(app.servers.active?.name ?? "Media")
        } detail: {
            PlaceStack(place: nav.place) { PlaceRoot(place: nav.place) }.id(nav.place)
                .safeAreaInset(edge: .bottom) { if app.audio.hasQueue { MiniPlayer().frame(maxWidth: 620).padding(.bottom, 8) } }
        }
    }
    private func rows(_ places: [Place]) -> some View { ForEach(places) { p in Label(p.title, systemImage: p.symbol).tag(p) } }
}
