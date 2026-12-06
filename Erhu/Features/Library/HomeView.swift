import SwiftUI

/// The Home destination: the Smart Playlists as a hero banner (whenever the library has songs),
/// Featured Radio Stations, Featured Albums, recently played albums and playlists, then tracks. The shelves scroll
/// away with the tracks; each shelf scrolls sideways on its own.
struct HomeView: View {
    @State private var releases = ReleaseChecker.shared
    @Environment(\.vybeEnabled) private var vybeEnabled
    @Environment(LibraryStore.self) private var library
    @Environment(MixStore.self) private var mixes
    @Environment(PlayerController.self) private var player
    @Environment(LibraryActions.self) private var actions
    @Environment(AppRouter.self) private var router
    @Environment(ServerStore.self) private var servers
    @State private var serverHome: (account: UUID, content: ServerHomeContent, songs: [Song])?

    private struct CatalogRequest: Equatable {
        let account: UUID?
        let version: Int
        let quality: StreamQuality?
        let songs: [Song]
        let albums: [Album]
        let recentAlbumIds: Set<String>
        let day: Int64
    }

    var body: some View {
        let account = servers.connectedAccount
        let remote = serverHome.flatMap { $0.account == account?.id ? $0 : nil }
        let request = CatalogRequest(
            account: account?.id, version: servers.catalogVersion, quality: account.map { servers.streamQuality(for: $0) },
            songs: library.songs, albums: library.albums,
            recentAlbumIds: Set(servers.recentAlbums.filter { $0.accountId == account?.id }.compactMap(\.albumId)),
            day: Int64(floor(Date().timeIntervalSince1970 / 86_400))
        )
        let songs = remote.map { library.songs + $0.songs } ?? library.songs
        let smart = mixes.mixes
        let visibleMixes = smart?.mixes.filter { vybeEnabled || ($0.kind != .yourSound && $0.kind != .aLittleDifferent) } ?? []
        let hasSongs = !songs.isEmpty
        let showsHero = hasSongs && (!visibleMixes.isEmpty || (vybeEnabled && smart?.needsMoreListening == true))
        let songActions = router.songActions(actions)
        let currentId = player.state.currentSong?.id
        LibraryRootScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if case .available(let release) = releases.state {
                    Button { router.open(.settingsPage(.about)) } label: {
                        Label("Erhu \(release.tag_name) is available", systemImage: "arrow.down.circle")
                            .font(.subheadline).padding(Spacing.lg)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if showsHero, let smart {
                    SmartMixHero(mixes: visibleMixes, needsMoreListening: vybeEnabled && smart.needsMoreListening,
                                 isActive: router.section == .home && (router.paths[.home]?.isEmpty ?? true) &&
                                     !router.showsNowPlaying && !router.showsSearch && !router.showsDrawer,
                                 onOpen: { router.open(.smartPlaylist($0)) }, onPlay: { actions.playMix($0) })
                        .padding(.top, Spacing.xs)
                        .padding(.bottom, Spacing.lg)
                }
                if vybeEnabled { RadioStationShelf(serverSongs: remote?.songs ?? []) }
                shelves(serverAlbums: remote?.content.featuredAlbums ?? [], showsRecentNote: hasSongs && servers.recentAlbums.isEmpty)
                if hasSongs {
                    SectionHeading(title: "Tracks", onMore: remote?.content.hasMoreTracks == true ? { router.open(.allSongs) } : nil)
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        TrackRow(song: song, isCurrent: song.id == currentId, actions: songActions) {
                            actions.play(songs, startIndex: index)
                        }
                    }
                } else {
                    emptyTracks(preparing: account.map { connected in
                        (servers.catalog(for: connected.id) != nil && remote == nil) || servers.isLoadingCatalog(for: connected.id)
                    } ?? false)
                }
            }
            .padding(.bottom, Spacing.lg)
        }
        .tracksLibraryScrolling()
        .refreshable {
            library.scan()
            servers.chooseRoutes()
            servers.refreshCatalogs(force: true)
        }
        .task(id: request) {
            guard let account, let catalog = servers.catalog(for: account.id) else {
                serverHome = nil
                return
            }
            let content = await Task.detached(priority: .utility) {
                ServerHomeContent(index: catalog, accountId: account.id, localAlbums: request.albums,
                                  localSongs: request.songs, recentAlbumIds: request.recentAlbumIds, day: request.day)
            }.value
            guard !Task.isCancelled, servers.connectedAccount?.id == account.id,
                  servers.catalogVersion == request.version else { return }
            let streamed = servers.streamSongs(content.tracks, account: account).filter(\.isStream)
            serverHome = (account.id, content, streamed)
        }
        .onAppear { if router.section == .home { mixes.start() } }
        .onChange(of: router.section) { _, section in if section == .home { mixes.start() } }
    }

    @ViewBuilder
    private func emptyTracks(preparing: Bool) -> some View {
        if preparing {
            ProgressView("Loading…").frame(maxWidth: .infinity).padding(Spacing.lg)
        } else if servers.selected != nil {
            let connected = servers.connectedAccount != nil
            EmptyState(message: connected ? "No songs found. Pull down to rescan." : "Server not connected",
                       systemImage: connected ? "music.note" : "wifi.slash")
        } else {
            EmptyState(message: library.isScanning ? "Scanning your music…" : "No songs yet. Add music with the Files app, Wi-Fi Transfer or the + button.",
                       systemImage: "house")
        }
    }

    @ViewBuilder
    private func shelves(serverAlbums: [AlbumGridItem], showsRecentNote: Bool) -> some View {
        let local = library.featuredAlbums.map(AlbumGridItem.local)
        let featured = local + serverAlbums.prefix(max(FeaturedAlbums.limit - local.count, 0))
        if !featured.isEmpty {
            Shelf(title: "Featured Albums") {
                ForEach(featured) { item in
                    Group {
                        switch item {
                        case .local(let album):
                            AlbumTile(album: album) { router.open(.album(album.id)) }
                        case .server(let accountId, let album):
                            ServerTile(accountId: accountId, title: album.name, subtitle: album.artist,
                                       coverArt: album.coverArt, showsStreamBadge: true) {
                                router.open(.serverAlbum(ServerRef(accountId: accountId, id: album.id, title: album.name)))
                            }
                        }
                    }
                    .frame(width: ArtworkSize.shelf)
                }
            }
            .padding(.bottom, Spacing.lg)
        }
        if !library.recentAlbums.isEmpty {
            Shelf(title: "Recently played albums") {
                ForEach(library.recentAlbums) { album in
                    AlbumTile(album: album) { router.open(.album(album.id)) }.frame(width: ArtworkSize.shelf)
                }
            }
            .padding(.bottom, Spacing.lg)
        } else if showsRecentNote {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeading(title: "Recently played albums")
                Text("Albums you play show up here.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Spacing.gutter)
            }
            .padding(.bottom, Spacing.lg)
        }
        RecentlyStreamedShelf()
        if !library.recentPlaylists.isEmpty {
            Shelf(title: "Recently played playlists") {
                ForEach(library.recentPlaylists) { playlist in
                    PlaylistTile(playlist: playlist) { router.open(.playlist(playlist.id)) }.frame(width: ArtworkSize.shelf)
                }
            }
            .padding(.bottom, Spacing.lg)
        }
    }
}

/// A lightweight selection from the same catalog index used by Albums and Songs.
struct ServerHomeContent: Sendable {
    static let trackLimit = 60
    let featuredAlbums: [AlbumGridItem]
    let tracks: [ServerSong]
    let hasMoreTracks: Bool

    init(index: ServerCatalogIndex, accountId: UUID, localAlbums: [Album], localSongs: [Song],
         recentAlbumIds: Set<String>, day: Int64) {
        let recent = Set(recentAlbumIds.compactMap { index.albumEntry($0)?.id })
        let candidates = ServerLibraryMerge.albums(local: [], server: index.catalog.albums, accountId: accountId,
                                                   sort: .title, searching: true, allLocal: localAlbums)
        let ranked = candidates.compactMap { item -> (item: AlbumGridItem, tier: Int, rank: Int64, albumId: String)? in
            guard case .server(_, let album) = item else { return nil }
            let fuller = index.songCount(ofAlbum: album.id) >= 3
            let tier = recent.contains(album.id) ? 2 : (fuller ? 0 : 1)
            let seed = Int64(bitPattern: ServerStreamPaths.hash(album.id))
            return (item, tier, FeaturedAlbums.dailyRank(seed, day), album.id)
        }
        featuredAlbums = ranked.sorted { ($0.tier, $0.rank, $0.albumId) < ($1.tier, $1.rank, $1.albumId) }
            .prefix(FeaturedAlbums.limit).map(\.item)

        let local = ServerLibraryMerge.SongKeys(localSongs)
        let eligible = index.catalog.songs.lazy.filter {
            $0.isVideo != true && !local.contains(title: $0.title, artist: $0.artist ?? "")
        }
        let preview = Array(eligible.prefix(Self.trackLimit + 1))
        tracks = Array(preview.prefix(Self.trackLimit))
        hasMoreTracks = preview.count > Self.trackLimit
    }
}

/// Which concepts lead the carousel: a fixed order for this app session (a new one each launch).
enum HomeSession {
    static let seed = Int64.random(in: .min ... .max)

    static func feature(_ mixes: [SmartMix], limit: Int, sessionSeed: Int64 = seed) -> [SmartMix] {
        Array(mixes.sorted { FeaturedAlbums.dailyRank(MixArt.seedOf($0.kind.key), sessionSeed) < FeaturedAlbums.dailyRank(MixArt.seedOf($1.kind.key), sessionSeed) }
            .prefix(limit))
    }
}

/// The Smart Playlists hero: one banner per mix, swiped sideways (and, while history is short,
/// a last page saying personal mixes come with listening). Tapping opens the mix; Play plays it.
struct SmartMixHero: View {
    let mixes: [SmartMix]
    let needsMoreListening: Bool
    var isActive = true
    let onOpen: (String) -> Void
    let onPlay: (String) -> Void
    @Environment(\.palette) private var palette
    @State private var page = 1
    @State private var visible = false
    @State private var interaction: UInt64 = 0
    /// While an automatic advance animates: its own completion settles the loop, not [page]'s change.
    @State private var autoAdvancing = false
    @GestureState private var dragging = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Rotation: Hashable {
        let active: Bool
        let count: Int
        let page: Int
        let interaction: UInt64
    }

    private static let maxBanners = 6
    private static let aspect: CGFloat = 1.75

    @State private var width: CGFloat = 360

    var body: some View {
        // The banners change every few hours (the same on every visit within that window).
        let featured = HomeSession.feature(mixes, limit: Self.maxBanners, sessionSeed: RadioRotation.slot(hours: RadioRotation.bannerHours))
        let count = featured.count + (needsMoreListening ? 1 : 0)
        let rotation = Rotation(active: isActive && visible && scenePhase == .active && !reduceMotion && !dragging,
                                count: count, page: page, interaction: interaction)
        let bannerWidth = max(width - Spacing.gutter * 2, 1)
        // Wide on every phone, never towering on a tablet or squashed on a small screen.
        let height = min(max(bannerWidth / Self.aspect, 168), 240)
        VStack(spacing: Spacing.sm) {
            if count > 0 {
                TabView(selection: $page) {
                    ForEach(Array(LoopingPages.indices(count: count)), id: \.self) { slot in
                        let index = LoopingPages.logical(slot, count: count)
                        Group {
                            if index < featured.count {
                                MixBanner(mix: featured[index], aspect: Float(bannerWidth / height),
                                          onOpen: { interaction &+= 1; onOpen(featured[index].kind.key) },
                                          onPlay: { interaction &+= 1; onPlay(featured[index].kind.key) })
                            } else {
                                MoreListeningBanner()
                            }
                        }
                        .frame(width: bannerWidth, height: height)
                        .tag(slot)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: height)
                .simultaneousGesture(DragGesture(minimumDistance: 10)
                    .updating($dragging) { _, active, _ in active = true })
                if count > 1 { PageDots(count: count, current: LoopingPages.logical(page, count: count)) }
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .reportsScrollVisibility { visible = $0 }
        .onChange(of: count, initial: true) { _, count in page = count > 1 ? 1 : 0 }
        .onChange(of: page) { _, slot in
            guard !autoAdvancing, LoopingPages.settled(slot, count: count) != slot else { return }
            // Let the swipe settle before moving to the identical real page, without animation.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                settleLoop(slot, count: count)
            }
        }
        .task(id: rotation) {
            guard rotation.active, rotation.count > 1 else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled else { return }
            let next = min(rotation.page + 1, rotation.count + 1)
            autoAdvancing = true
            // Jump from the copy at either end to the real page only once the slide has finished:
            // a fixed delay shorter than the animation snapped the banner mid-slide at every wrap.
            withAnimation(.smooth(duration: 0.45)) { page = next } completion: {
                autoAdvancing = false
                settleLoop(next, count: rotation.count)
            }
        }
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { width = geometry.size.width }
                .onChange(of: geometry.size.width) { _, new in width = new }
        })
    }

    /// From a looping copy at either end to the identical real page, without animation.
    private func settleLoop(_ slot: Int, count: Int) {
        let settled = LoopingPages.settled(slot, count: count)
        guard settled != slot, page == slot else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { page = settled }
    }
}

/// One mix as a banner: its art across the whole banner, the text and Play in its clear side.
private struct MixBanner: View {
    let mix: SmartMix
    let aspect: Float
    let onOpen: () -> Void
    let onPlay: () -> Void

    var body: some View {
        let (art, look) = MixArtCache.banner(mix.kind, aspect: aspect)
        let text = Color(argb: look.text)
        let quiet = Color(argb: look.text, alpha: BannerLook.secondaryAlpha)
        Button(action: onOpen) {
            ZStack(alignment: .leading) {
                // The art is drawn for text on the left; in right-to-left languages it is mirrored
                // so it stays clear of the text on the right.
                MixArtCanvas(art: art).flipsForRightToLeftLayoutDirection(true)
                if look.veilAlpha > 0 {
                    let veil = Color(argb: look.veil)
                    LinearGradient(stops: [
                        .init(color: veil.opacity(Double(look.veilAlpha)), location: 0),
                        .init(color: veil.opacity(Double(look.veilAlpha)), location: 0.5),
                        .init(color: veil.opacity(Double(look.veilAlpha * 0.4)), location: 0.64),
                        .init(color: veil.opacity(0), location: 0.82),
                    ], startPoint: .leading, endPoint: .trailing)
                }
                GeometryReader { geometry in
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("SMART PLAYLIST").font(.caption2.weight(.medium)).foregroundStyle(quiet)
                        Text(mix.title).font(.title3.weight(.bold)).foregroundStyle(text).lineLimit(2)
                        Text(mix.description).font(.caption).foregroundStyle(quiet).lineLimit(2)
                        Spacer(minLength: 0)
                        HStack(spacing: Spacing.md) {
                            Button(action: onPlay) {
                                HStack(spacing: Spacing.xs) {
                                    Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
                                    Text("Play").font(.subheadline.weight(.bold))
                                }
                                .foregroundStyle(Color(argb: look.onText))
                                .padding(.leading, Spacing.md)
                                .padding(.trailing, Spacing.lg)
                                .frame(height: 40)
                                .background(Capsule().fill(text))
                            }
                            .pressable()
                            .accessibilityLabel("Play \(mix.title)")
                            Text(countLabel(mix.songIds.count, .song)).font(.caption).foregroundStyle(quiet).lineLimit(1)
                        }
                    }
                    .padding(Spacing.lg)
                    .frame(width: geometry.size.width * 0.54, height: geometry.size.height, alignment: .topLeading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
        .buttonStyle(PressScaleStyle(scale: 0.98))
        .accessibilityLabel("Open \(mix.title)")
    }
}

/// While history is short: the honest note, in the banner's shape and the theme's own colours.
private struct MoreListeningBanner: View {
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Image(systemName: "waveform").foregroundStyle(palette.primary)
            Text("More mixes are on the way").font(.headline).foregroundStyle(palette.onSurfaceVariant)
            Text("Keep listening and Erhu will build mixes from your plays.").font(.caption).foregroundStyle(palette.onSurfaceVariant)
        }
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.large, style: .continuous).fill(palette.surfaceVariant))
    }
}

struct PageDots: View {
    let count: Int
    let current: Int
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(0..<max(count, 0), id: \.self) { index in
                Capsule()
                    .fill(index == current ? palette.primary : palette.onSurface.opacity(0.32))
                    .frame(width: index == current ? 18 : 6, height: 6)
                    .accessibilityLabel("Page \(index + 1)")
                    .accessibilityValue(index == current ? "Current" : "")
                    .accessibilityAddTraits(index == current ? .isSelected : [])
                    .accessibilityIdentifier("smartPlaylistDot-\(index)")
            }
        }
        // One discrete highlight; wraparound must not animate two selected-looking capsules.
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("smartPlaylistDots")
        .frame(maxWidth: .infinity)
    }
}
