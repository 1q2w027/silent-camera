import AVKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

final class Capture {
  let url: URL
  let date = Date()
  var identifier: String?
  init(url: URL) { self.url = url }
}

struct Media {
  let asset: PHAsset?
  let local: Capture?
  var video: Bool { asset?.mediaType == .video || local?.url.pathExtension == "mov" }
  var date: Date? { asset?.creationDate ?? local?.date }
  var key: String { asset?.localIdentifier ?? local!.url.absoluteString }
}

#if DEBUG
  enum GalleryTiming {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-timeGallery")
    static var drawn = false
    static var events = ""
    static func record(_ message: String) {
      guard enabled else { return }
      events += message + "\n"
      try? events.write(
        to: FileManager.default.temporaryDirectory.appendingPathComponent("gallery-timing.txt"),
        atomically: true, encoding: .utf8)
    }
    static func mark(_ event: String) {
      if enabled { record(event + " " + String(Int((CACurrentMediaTime() - tap) * 1000)) + " ms") }
    }
    static var tap = 0.0
    static let repeatCount = ProcessInfo.processInfo.arguments.contains("-largeLibrary") ? 10000 : 1
  }
#endif

struct Library {
  let assets: PHFetchResult<PHAsset>?
  let extras: [Capture]
  var assetCount: Int {
    #if DEBUG && targetEnvironment(simulator)
      return (assets?.count ?? 0) * GalleryTiming.repeatCount
    #else
      return assets?.count ?? 0
    #endif
  }
  var count: Int { assetCount + extras.count }
  init() {
    assets = nil
    extras = []
  }
  static func pages(around index: Int, count: Int) -> Range<Int> {
    max(0, index - 16)..<min(count, index + 17)
  }
  init(_ recent: [Capture]) {
    let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if access == .authorized || access == .limited {
      let options = PHFetchOptions()
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
      options.predicate = NSPredicate(
        format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue,
        PHAssetMediaType.video.rawValue)
      assets = PHAsset.fetchAssets(with: options)
      var accessible = Set<String>()
      if access == .limited {
        let ids = recent.compactMap(\.identifier)
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects {
          item, _, _ in
          accessible.insert(item.localIdentifier)
        }
      }
      extras = recent.filter { item in
        guard let id = item.identifier else { return true }
        return access == .limited
          && !accessible.contains(id)
      }
    } else {
      assets = nil
      extras = recent
    }
  }
  subscript(_ index: Int) -> Media {
    let n = assetCount
    if index < n { return Media(asset: assets!.object(at: index % assets!.count), local: nil) }
    return Media(asset: nil, local: extras[index - n])
  }
  func start(_ recent: [Capture]) -> Int {
    if let id = recent.last?.identifier, assets?.lastObject?.localIdentifier == id {
      return max(0, assetCount - 1)
    }
    if let last = recent.last, let id = last.identifier, let assets,
      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    {
      let i = assets.index(of: asset)
      if i != NSNotFound { return i }
    }
    return max(0, count - 1)
  }
}

// Keep a small set of screen images, keyed by asset revision. Originals remain in Photos.
@MainActor
enum DisplayImages {
  static let size = CGSize(width: 1440, height: 2160)
  private static let images: NSCache<NSString, UIImage> = {
    let store = NSCache<NSString, UIImage>()
    store.countLimit = 4
    store.totalCostLimit = 36 * 1024 * 1024
    return store
  }()
  static func key(_ asset: PHAsset) -> NSString {
    (asset.localIdentifier + ":" + String(asset.modificationDate?.timeIntervalSince1970 ?? 0))
      as NSString
  }
  static func get(_ asset: PHAsset) -> UIImage? { images.object(forKey: key(asset)) }
  static func put(_ image: UIImage, for asset: PHAsset) {
    guard let cg = image.cgImage else { return }
    images.setObject(image, forKey: key(asset), cost: cg.bytesPerRow * cg.height)
  }
  static func clear() { images.removeAllObjects() }
}

extension Engine {
  @MainActor func refreshThumbnail() {
    guard UserDefaults.standard.bool(forKey: "openedGallery"), recent.isEmpty else { return }
    Task {
      let asset = await Task.detached(priority: .userInitiated) { () -> PHAsset? in
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .limited || status == .authorized else { return nil }
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(
          format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue,
          PHAssetMediaType.video.rawValue)
        return PHAsset.fetchAssets(with: options).firstObject
      }.value
      guard let asset, recent.isEmpty else { return }
      let prewarm = PHImageRequestOptions()
      prewarm.deliveryMode = .opportunistic
      prewarm.resizeMode = .fast
      prewarm.isNetworkAccessAllowed = false
      PHImageManager.default().requestImage(
        for: asset, targetSize: DisplayImages.size, contentMode: .aspectFit, options: prewarm
      ) { image, info in
        DispatchQueue.main.async {
          guard self.recent.isEmpty, let image else { return }
          if info?[PHImageResultIsDegradedKey] as? Bool != true {
            DisplayImages.put(image, for: asset)
          }
          self.thumbnailID = asset.localIdentifier
          self.thumbnail = image
        }
      }
    }
  }
}

struct Gallery: View {
  @ObservedObject var engine: Engine
  @Environment(\.dismiss) var dismiss
  @State private var library = Library()
  @State private var pages = 0..<0
  @State private var index: Int?
  @State private var chrome = true
  @State private var zoomed = false
  @State private var info = false
  @State private var share: SharedFile?
  @State private var busy = false
  @State private var problem = ""
  @State private var loaded = false
  @State private var version = 0
  @State private var pendingPage: Int?

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      // Keep the cached image in place while the scroll view positions its initial page.
      if let preview = openingPreview {
        Image(uiImage: preview).resizable().scaledToFit().ignoresSafeArea()
          #if DEBUG
            .onAppear { GalleryTiming.mark("cached preview") }
          #endif
      }
      if library.count > 0 {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 0) {
            ForEach(pages, id: \.self) { i in
              let media = library[i]
              MediaPage(
                media: media, active: i == index, chrome: $chrome, zoomed: $zoomed,
                preview: i == index ? thumbnail(for: media) : nil
              )
              .id(media.key).containerRelativeFrame(.horizontal).id(i)
            }
          }.scrollTargetLayout()
        }
        .scrollIndicators(.hidden).scrollTargetBehavior(.paging)
        .defaultScrollAnchor(initialPageAnchor, for: .initialOffset)
        .scrollPosition(id: $index, anchor: .center).scrollDisabled(zoomed)
        .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.999) { visible in
          if let pendingPage, visible.contains(pendingPage) {
            self.pendingPage = nil
            #if DEBUG
              GalleryTiming.mark("selected page centered")
            #endif
          }
        }
        .opacity(pendingPage == nil ? 1 : 0)
        .allowsHitTesting(pendingPage == nil)
        .accessibilityHidden(pendingPage != nil)
        .ignoresSafeArea().id(version)
        .onChange(of: index) { _, _ in zoomed = false }
        .onScrollPhaseChange { _, phase in
          guard phase == .idle, pendingPage == nil, let index else { return }
          if (index < pages.lowerBound + 4 && pages.lowerBound > 0)
            || (index >= pages.upperBound - 4 && pages.upperBound < library.count)
          {
            pages = Library.pages(around: index, count: library.count)
          }
        }
      } else if loaded {
        ContentUnavailableView {
          Label("No photos available", systemImage: "photo.on.rectangle")
        } description: {
          Text("Take a photo or allow access to your library.")
        } actions: {
          Button("Open Settings") {
            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
          }
        }
      } else if engine.thumbnail == nil {
        ProgressView()
      }
      if pendingPage != nil && openingPreview == nil {
        ProgressView()
      }
      if chrome {
        VStack {
          header
          Spacer()
          if let index, index < library.count {
            Filmstrip(library: library, selected: index) { target in
              zoomed = false
              if !pages.contains(target) {
                pages = Library.pages(around: target, count: library.count)
                pendingPage = target
                version += 1
              }
              self.index = target
            }.frame(height: 56).id(version)
            toolbar(library[index])
          }
        }.padding(.vertical, 6)
      }
      if busy { ProgressView().padding(24).glass().contentShape(Rectangle()) }
    }
    .foregroundStyle(.white).buttonStyle(.plain).statusBarHidden()
    .simultaneousGesture(
      DragGesture(minimumDistance: 55).onEnded { g in
        if !zoomed && g.translation.height > 90
          && g.translation.height > abs(g.translation.width) * 2
        {
          dismiss()
        }
      }
    )
    .task {
      if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      }
      UserDefaults.standard.set(true, forKey: "openedGallery")
      await reload()
      if engine.thumbnail == nil { engine.refreshThumbnail() }
    }
    .sheet(item: $share) { ShareSheet(file: $0) }
    .sheet(isPresented: $info) {
      if let index, index < library.count {
        let media = library[index]
        VStack(spacing: 15) {
          Image(systemName: media.video ? "video" : "photo").font(.largeTitle)
          if let date = media.date { Text(date.formatted(date: .long, time: .standard)).bold() }
          if let a = media.asset {
            Text("\(a.pixelWidth) × \(a.pixelHeight) pixels")
            if media.video { Text(String(format: "%.1f seconds", a.duration)) }
          } else {
            Text("Session copy · \(media.local?.url.pathExtension.uppercased() ?? "")")
          }
          Button("Done") { info = false }
        }.presentationDetents([.height(260)]).presentationDragIndicator(.visible)
      }
    }
    .alert(
      "Unable to complete action",
      isPresented: Binding(get: { !problem.isEmpty }, set: { if !$0 { problem = "" } })
    ) {
      Button("OK") {}
    } message: {
      Text(problem)
    }
  }

  private var openingPreview: UIImage? {
    if let pendingPage { return thumbnail(for: library[pendingPage]) }
    return loaded ? nil : engine.thumbnail
  }

  private func thumbnail(for media: Media) -> UIImage? {
    if let identifier = engine.thumbnailID, media.asset?.localIdentifier == identifier {
      return engine.thumbnail
    }
    if let capture = media.local, capture === engine.recent.last {
      return engine.thumbnail
    }
    return nil
  }

  private var initialPageAnchor: UnitPoint {
    guard let pendingPage, pages.count > 1 else { return .leading }
    let fraction = Double(pendingPage - pages.lowerBound) / Double(pages.count - 1)
    return UnitPoint(x: fraction, y: 0.5)
  }

  func reload(keeping old: Int? = nil) async {
    let recent = engine.recent
    let (new, selected) = await Task.detached(priority: .userInitiated) {
      let snapshot = Library(recent)
      let target = old ?? snapshot.start(recent)
      return (snapshot, min(target, max(0, snapshot.count - 1)))
    }.value
    guard !Task.isCancelled else { return }
    #if DEBUG
      if new.count > 0 {
        GalleryTiming.mark(new[selected].video ? "selected video" : "selected photo")
      }
    #endif
    library = new
    pages = Library.pages(around: selected, count: new.count)
    pendingPage = new.count == 0 ? nil : selected
    index = pendingPage
    version += 1
    zoomed = false
    loaded = true
    #if DEBUG
      GalleryTiming.mark("library loaded")
    #endif
  }

  var header: some View {
    HStack {
      Button {
        dismiss()
      } label: {
        Image(systemName: "chevron.left").frame(width: 44, height: 44).glass().contentShape(
          Rectangle())
      }.accessibilityLabel("Back to camera")
      Spacer()
      if let index, index < library.count, let date = library[index].date {
        VStack(spacing: 1) {
          Text(
            Calendar.current.isDateInToday(date)
              ? "Today" : date.formatted(date: .abbreviated, time: .omitted)
          ).font(.subheadline.bold())
          Text(date.formatted(date: .omitted, time: .shortened)).font(.caption)
        }.padding(.horizontal, 18).frame(height: 48).glass().contentShape(Rectangle())
      }
      Spacer()
      Button {
        info = true
      } label: {
        Image(systemName: "info.circle").frame(width: 44, height: 44).glass().contentShape(
          Rectangle())
      }.disabled(library.count == 0).accessibilityLabel("Information")
    }.font(.title3).padding(.horizontal, 16)
  }
  func toolbar(_ media: Media) -> some View {
    HStack {
      Button {
        export(media)
      } label: {
        Image(systemName: "square.and.arrow.up").frame(width: 48, height: 48).glass().contentShape(
          Rectangle())
      }.accessibilityLabel("Share")
      Spacer()
      if let asset = media.asset {
        Button {
          change(asset, delete: false)
        } label: {
          Image(systemName: asset.isFavorite ? "heart.fill" : "heart").foregroundStyle(
            asset.isFavorite ? Color.red : .white
          ).frame(width: 50, height: 48).glass().contentShape(Rectangle())
        }.disabled(!asset.canPerform(.properties)).accessibilityLabel("Toggle favorite")
        Spacer()
        Button {
          change(asset, delete: true)
        } label: {
          Image(systemName: "trash").frame(width: 48, height: 48).glass().contentShape(Rectangle())
        }.disabled(!asset.canPerform(.delete)).accessibilityLabel("Delete from Photos")
      }
    }.font(.title2).padding(.horizontal, 20).disabled(busy)
  }

  func change(_ asset: PHAsset, delete: Bool) {
    let position = index
    busy = true
    Task {
      defer { busy = false }
      do {
        try await PHPhotoLibrary.shared().performChanges {
          if delete {
            PHAssetChangeRequest.deleteAssets([asset] as NSArray)
          } else {
            PHAssetChangeRequest(for: asset).isFavorite = !asset.isFavorite
          }
        }
        if delete {
          DisplayImages.clear()
          let wasLast = engine.recent.last?.identifier == asset.localIdentifier
          engine.recent.removeAll { $0.identifier == asset.localIdentifier }
          if wasLast || engine.recent.isEmpty {
            engine.thumbnail = nil
            engine.thumbnailID = engine.recent.last?.identifier
            if let last = engine.recent.last {
              engine.thumbnail = UIImage(contentsOfFile: last.url.path)?.preparingThumbnail(
                of: CGSize(width: 200, height: 200))
            } else {
              engine.refreshThumbnail()
            }
          }
        }
        await reload(keeping: position)
      } catch {
        if (error as NSError).code != PHPhotosError.userCancelled.rawValue {
          problem = error.localizedDescription
        }
      }
    }
  }

  func export(_ media: Media) {
    if let url = media.local?.url {
      share = SharedFile(url: url)
      return
    }
    guard let asset = media.asset else { return }
    busy = true
    if media.video {
      let opts = PHVideoRequestOptions()
      opts.isNetworkAccessAllowed = true
      PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { value, _, _ in
        DispatchQueue.main.async {
          busy = false
          if let url = (value as? AVURLAsset)?.url {
            share = SharedFile(url: url)
          } else {
            problem = "Video unavailable for sharing."
          }
        }
      }
    } else {
      let options = PHImageRequestOptions()
      options.isNetworkAccessAllowed = true
      PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
        data, uti, _, _ in
        DispatchQueue.main.async {
          busy = false
          guard let data else {
            problem = "Photo unavailable for sharing."
            return
          }
          let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
          let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString + "." + ext)
          do {
            try data.write(to: url)
            share = SharedFile(url: url, temporary: true)
          } catch { problem = error.localizedDescription }
        }
      }
    }
  }
}
struct SharedFile: Identifiable {
  let id = UUID()
  let url: URL
  var temporary = false
}
struct ShareSheet: UIViewControllerRepresentable {
  let file: SharedFile
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
    if file.temporary {
      controller.completionWithItemsHandler = { _, _, _, _ in
        try? FileManager.default.removeItem(at: file.url)
      }
    }
    return controller
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct MediaPage: View {
  let media: Media
  let active: Bool
  @Binding var chrome: Bool
  @Binding var zoomed: Bool
  let preview: UIImage?
  @State private var player: AVPlayer?
  @State private var request = PHInvalidImageRequestID
  @State private var failed = false
  @State private var starting = false
  @State private var token = UUID()
  var body: some View {
    ZStack {
      if let player, active {
        VideoPlayer(player: player).padding(.top, chrome ? 106 : 0).padding(
          .bottom, chrome ? 165 : 0
        )
        .onAppear { player.play() }
      } else {
        MediaImage(
          media: media, small: false, chrome: $chrome, zoomed: $zoomed, preview: preview,
          active: active)
        if media.video && active {
          if starting {
            ProgressView().padding(22).glass()
          } else {
            Button(action: play) {
              Image(systemName: failed ? "arrow.clockwise" : "play.fill").font(.title)
                .frame(width: 68, height: 68).glass().contentShape(Circle())
            }.accessibilityLabel(failed ? "Retry video" : "Play video")
          }
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: active) { _, enabled in if !enabled { stop() } }
      .onDisappear { stop() }
  }
  func play() {
    guard active, !starting else { return }
    if let asset = media.asset {
      starting = true
      let current = token
      let options = PHVideoRequestOptions()
      options.isNetworkAccessAllowed = true
      request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) {
        item, _ in
        DispatchQueue.main.async {
          guard current == token else { return }
          starting = false
          if let item { player = AVPlayer(playerItem: item) } else { failed = true }
        }
      }
    } else if let url = media.local?.url {
      player = AVPlayer(url: url)
    }
  }
  func stop() {
    token = UUID()
    player?.pause()
    player = nil
    starting = false
    if request != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(request) }
  }
}

struct MediaImage: View {
  let media: Media
  let small: Bool
  @Binding var chrome: Bool
  @Binding var zoomed: Bool
  var preview: UIImage? = nil
  var active = false
  @State private var image: UIImage?
  @State private var detail: UIImage?
  @State private var detailRequest = PHInvalidImageRequestID
  @State private var imageToken = UUID()
  @State private var request = PHInvalidImageRequestID
  @State private var failed = false
  var body: some View {
    ZStack {
      if let image = detail ?? image ?? preview {
        if small {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          ZoomPhoto(image: image, chrome: $chrome, zoomed: $zoomed, active: active)
            #if DEBUG
              .onAppear { if active { GalleryTiming.mark("page preview") } }
            #endif
        }
      } else if failed {
        Image(systemName: "icloud.slash")
      } else if small {
        Color(white: 0.18)
      } else {
        ProgressView()
      }
    }.task(id: active) {
      if request != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(request) }
      let token = UUID()
      imageToken = token
      if let asset = media.asset {
        if !small, let cached = DisplayImages.get(asset) {
          image = cached
          #if DEBUG
            if active {
              GalleryTiming.mark("screen image cached")
              GalleryTiming.drawn = true
            }
          #endif
          return
        }
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = active || small
        opts.deliveryMode = small ? .highQualityFormat : .opportunistic
        opts.resizeMode = .fast
        let size = small ? CGSize(width: 150, height: 150) : DisplayImages.size
        request = PHImageManager.default().requestImage(
          for: asset, targetSize: size, contentMode: small ? .aspectFill : .aspectFit, options: opts
        ) { value, info in
          if info?[PHImageCancelledKey] as? Bool == true { return }
          DispatchQueue.main.async {
            guard imageToken == token else { return }
            if let value {
              if !small && info?[PHImageResultIsDegradedKey] as? Bool != true {
                DisplayImages.put(value, for: asset)
              }
              image = value
              #if DEBUG
                if active && !small && !GalleryTiming.drawn
                  && info?[PHImageResultIsDegradedKey] as? Bool == true
                {
                  GalleryTiming.mark("quick image")
                }
                if active && !small && !GalleryTiming.drawn
                  && info?[PHImageResultIsDegradedKey] as? Bool != true
                {
                  GalleryTiming.mark(
                    media.video ? "video poster delivered" : "selected photo delivered")
                  GalleryTiming.drawn = true
                }
              #endif
            }
            failed = value == nil && image == nil
          }
        }
      } else if let url = media.local?.url {
        if media.video {
          let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
          generator.appliesPreferredTrackTransform = true
          generator.maximumSize = CGSize(width: 240, height: 240)
          image = (try? await generator.image(at: .zero)).map { UIImage(cgImage: $0.image) }
        } else {
          let original = UIImage(contentsOfFile: url.path)
          if small {
            image = await original?.byPreparingThumbnail(ofSize: CGSize(width: 150, height: 150))
          } else {
            image = original
          }
        }
        failed = image == nil
      }
    }
    .onChange(of: zoomed && active) { _, wantsDetail in
      guard !small, let asset = media.asset, !media.video else { return }
      if !wantsDetail {
        if detailRequest != PHInvalidImageRequestID {
          PHImageManager.default().cancelImageRequest(detailRequest)
        }
        detail = nil
        return
      }
      let token = imageToken
      let options = PHImageRequestOptions()
      options.deliveryMode = .highQualityFormat
      options.isNetworkAccessAllowed = true
      detailRequest = PHImageManager.default().requestImage(
        for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: options
      ) { value, _ in
        DispatchQueue.main.async { if imageToken == token && zoomed { detail = value } }
      }
    }.onDisappear {
      imageToken = UUID()
      if detailRequest != PHInvalidImageRequestID {
        PHImageManager.default().cancelImageRequest(detailRequest)
      }
      detail = nil
      if request != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(request) }
      image = nil
    }
  }
}

struct ZoomPhoto: UIViewRepresentable {
  let image: UIImage

  @Binding var chrome: Bool
  @Binding var zoomed: Bool
  let active: Bool
  func makeUIView(context: Context) -> PhotoScroll {
    let view = PhotoScroll()
    view.onTap = { withAnimation(.easeInOut(duration: 0.18)) { chrome.toggle() } }
    view.onScale = { value in
      zoomed = value
      if value { chrome = false }
    }
    return view
  }
  func updateUIView(_ view: PhotoScroll, context: Context) {
    #if DEBUG && targetEnvironment(simulator)
      view.accessibilityIdentifier = active ? "Photo layout" : nil
    #endif
    if view.photo.image !== image {
      view.photo.image = image
      if view.zoomScale == 1 { view.lastSize = .zero }
      view.setNeedsLayout()
    }
  }
}

final class PhotoScroll: UIScrollView, UIScrollViewDelegate {
  let photo = UIImageView()
  var onTap: () -> Void = {}
  var onScale: (Bool) -> Void = { _ in }
  var lastSize = CGSize.zero
  override init(frame: CGRect) {
    super.init(frame: frame)
    delegate = self
    maximumZoomScale = 8
    showsHorizontalScrollIndicator = false
    showsVerticalScrollIndicator = false
    contentInsetAdjustmentBehavior = .never
    addSubview(photo)
    let single = UITapGestureRecognizer(target: self, action: #selector(toggle))
    let double = UITapGestureRecognizer(target: self, action: #selector(magnify))
    double.numberOfTapsRequired = 2
    single.require(toFail: double)
    addGestureRecognizer(single)
    addGestureRecognizer(double)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    guard let image = photo.image, bounds.size != lastSize, bounds.width > 0, bounds.height > 0
    else { return }
    #if DEBUG && targetEnvironment(simulator)
      if accessibilityValue == nil {
        isAccessibilityElement = true
        accessibilityValue = String(Int((CACurrentMediaTime() - GalleryTiming.tap) * 1000))
      }
    #endif

    lastSize = bounds.size
    zoomScale = 1
    let size = AVMakeRect(aspectRatio: image.size, insideRect: bounds).size
    photo.frame = CGRect(origin: .zero, size: size)
    contentSize = size
    centerPhoto()
  }
  func centerPhoto() {
    photo.center = CGPoint(
      x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
  }
  func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
  func scrollViewDidZoom(_ scrollView: UIScrollView) {
    centerPhoto()
    onScale(zoomScale > 1.01)
  }
  @objc func toggle() { onTap() }
  @objc func magnify(_ tap: UITapGestureRecognizer) {
    if zoomScale > 1 {
      setZoomScale(1, animated: true)
      return
    }
    let p = tap.location(in: photo)
    zoom(
      to: CGRect(
        x: p.x - bounds.width / 6, y: p.y - bounds.height / 6, width: bounds.width / 3,
        height: bounds.height / 3), animated: true)
  }
}
