@preconcurrency import CarPlay
import CoreModels
import DesignSystem
import MediaEngine
import UIKit

/// CarPlay interface for browsing and playing music from the server.
@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        configureNowPlayingTemplate()

        let listenNow = CPListTemplate(title: "Listen Now", sections: [])
        listenNow.tabImage = UIImage(systemName: "play.circle.fill")

        let playlists = CPListTemplate(title: "Playlists", sections: [])
        playlists.tabImage = UIImage(systemName: "music.note.list")

        let albums = CPListTemplate(title: "Albums", sections: [])
        albums.tabImage = UIImage(systemName: "square.stack.fill")

        let artists = CPListTemplate(title: "Artists", sections: [])
        artists.tabImage = UIImage(systemName: "music.mic")

        let tabs = CPTabBarTemplate(templates: [listenNow, playlists, albums, artists])
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)

        Task {
            await loadListenNow(into: listenNow)
            await loadPlaylists(into: playlists)
            await loadAlbums(into: albums)
            await loadArtists(into: artists)
        }
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        self.interfaceController = nil
    }

    private func configureNowPlayingTemplate() {
        let nowPlaying = CPNowPlayingTemplate.shared
        let shuffle = CPNowPlayingShuffleButton { _ in
            AppModel.shared.audio.toggleShuffle()
        }
        let repeatButton = CPNowPlayingRepeatButton { _ in
            AppModel.shared.audio.cycleRepeat()
        }
        // Until the car is disconnected, the heart follows the song.
        guard interfaceController != nil else { return }
        withObservationTracking {
            let app = AppModel.shared
            guard let track = app.audio.current, !track.isLive else { return nowPlaying.updateNowPlayingButtons([shuffle, repeatButton]) }
            let on = app.favorites.ids.contains(track.id)
            let heart = CPNowPlayingImageButton(image: UIImage(systemName: on ? "heart.fill" : "heart") ?? UIImage()) { _ in app.setFavorite([track], !on) }
            nowPlaying.updateNowPlayingButtons([shuffle, heart, repeatButton])
        } onChange: { [weak self] in
            Task { @MainActor in self?.configureNowPlayingTemplate() }
        }
    }

    private func loadListenNow(into template: CPListTemplate) async {
        let app = AppModel.shared
        var sections: [CPListSection] = []

        if app.audio.hasQueue, let current = app.audio.current {
            let item = CPListItem(text: current.title, detailText: app.audio.detail)
            item.isPlaying = app.audio.isPlaying
            item.handler = { [weak self] _, done in
                self?.openNowPlaying()
                done()
            }
            sections.append(CPListSection(items: [item], header: "Now Playing", sectionIndexTitle: nil))
        }

        if let mixes = try? await app.fetch(.mixes), !mixes.isEmpty {
            let items = mixes.prefix(20).map { mix -> CPListItem in
                let item = CPListItem(text: mix.name, detailText: Formatting.count(mix.tracks, "track"))
                item.handler = { [weak self] _, done in
                    Task {
                        if let detail = try? await app.fetch(.mix(mix.id)), !detail.tracks.isEmpty {
                            app.audio.play(detail.tracks)
                            self?.openNowPlaying()
                        }
                        done()
                    }
                }
                return item
            }
            sections.append(CPListSection(items: items, header: "Mixes", sectionIndexTitle: nil))
        }

        let stations = await app.stations().list
        if !stations.isEmpty {
            let items = stations.enumerated().map { index, station -> CPListItem in
                let item = CPListItem(text: station.name, detailText: station.genre)
                item.handler = { [weak self] _, done in
                    app.audio.play(stations.map(\.track), startAt: index)
                    self?.openNowPlaying()
                    done()
                }
                return item
            }
            sections.append(CPListSection(items: items, header: "Radio", sectionIndexTitle: nil))
        }

        if let history = try? await app.fetch(.musicHistory), !history.recent.isEmpty {
            let tracks = Array(history.recent.prefix(25))
            let items = tracks.enumerated().map { index, track -> CPListItem in
                let item = CPListItem(text: track.title, detailText: "\(track.artist) · \(track.album)")
                item.handler = { [weak self] _, done in
                    app.audio.play(tracks, startAt: index)
                    self?.openNowPlaying()
                    done()
                }
                return item
            }
            sections.append(CPListSection(items: items, header: "Recently Played", sectionIndexTitle: nil))
        }

        template.updateSections(sections)
    }

    private func loadPlaylists(into template: CPListTemplate) async {
        let app = AppModel.shared
        guard let list = try? await app.fetch(.playlists) else { return }
        let items = list.prefix(50).map { playlist -> CPListItem in
            let item = CPListItem(text: playlist.name, detailText: Formatting.count(playlist.tracks, "track"))
            item.handler = { [weak self] _, done in
                Task {
                    if let detail = try? await app.fetch(.playlist(playlist.id)) {
                        let tracks = detail.tracks.map(\.track)
                        if !tracks.isEmpty {
                            app.audio.play(tracks)
                            self?.openNowPlaying()
                        }
                    }
                    done()
                }
            }
            return item
        }
        template.updateSections([CPListSection(items: items)])
    }

    private func loadAlbums(into template: CPListTemplate) async {
        let app = AppModel.shared
        guard let page = try? await app.fetch(.albums(limit: 50)) else { return }
        let items = page.items.map { album -> CPListItem in
            let detail = album.year > 0 ? "\(album.artist) · \(album.year)" : album.artist
            let item = CPListItem(text: album.title, detailText: detail)
            item.handler = { [weak self] _, done in
                Task {
                    if let detail = try? await app.fetch(.album(album.id)), !detail.tracks.isEmpty {
                        app.audio.play(detail.tracks)
                        self?.openNowPlaying()
                    }
                    done()
                }
            }
            return item
        }
        template.updateSections([CPListSection(items: items)])
    }

    private func loadArtists(into template: CPListTemplate) async {
        let app = AppModel.shared
        guard let page = try? await app.fetch(.artists(limit: 50)) else { return }
        let items = page.items.map { artist -> CPListItem in
            let item = CPListItem(text: artist.name, detailText: Formatting.count(artist.albums, "album"))
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, done in
                Task {
                    await self?.openArtist(artist)
                    done()
                }
            }
            return item
        }
        template.updateSections([CPListSection(items: items)])
    }

    private func openArtist(_ artist: Artist) async {
        let app = AppModel.shared
        guard let detail = try? await app.fetch(.artist(artist.id)) else { return }
        var sections: [CPListSection] = []

        if !detail.tracks.isEmpty {
            let trackItems = detail.tracks.prefix(20).enumerated().map { index, track -> CPListItem in
                let item = CPListItem(text: track.title, detailText: track.album)
                item.handler = { [weak self] _, done in
                    app.audio.play(detail.tracks, startAt: index)
                    self?.openNowPlaying()
                    done()
                }
                return item
            }
            sections.append(CPListSection(items: trackItems, header: "Top Tracks", sectionIndexTitle: nil))
        }

        if !detail.albums.isEmpty {
            let albumItems = detail.albums.map { album -> CPListItem in
                let item = CPListItem(text: album.title, detailText: album.year > 0 ? String(album.year) : nil)
                item.handler = { [weak self] _, done in
                    Task {
                        if let albumDetail = try? await app.fetch(.album(album.id)), !albumDetail.tracks.isEmpty {
                            app.audio.play(albumDetail.tracks)
                            self?.openNowPlaying()
                        }
                        done()
                    }
                }
                return item
            }
            sections.append(CPListSection(items: albumItems, header: "Albums", sectionIndexTitle: nil))
        }

        let list = CPListTemplate(title: detail.name, sections: sections)
        _ = try? await interfaceController?.pushTemplate(list, animated: true)
    }

    private func openNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        guard interfaceController?.topTemplate !== nowPlaying else { return }
        Task {
            try? await interfaceController?.pushTemplate(nowPlaying, animated: true)
        }
    }
}
