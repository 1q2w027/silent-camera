import Photos
import SwiftUI

/// The collection view asks for visible thumbnails only, even at the end of a large library.
struct Filmstrip: UIViewRepresentable {
  let library: Library
  let selected: Int
  let choose: (Int) -> Void

  func makeCoordinator() -> Source { Source(self) }
  func makeUIView(context: Context) -> UICollectionView {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .horizontal
    layout.itemSize = CGSize(width: 32, height: 54)
    layout.minimumLineSpacing = 1
    layout.minimumInteritemSpacing = 0
    layout.sectionInset = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
    view.showsHorizontalScrollIndicator = false
    view.backgroundColor = .clear
    view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "thumb")
    view.delegate = context.coordinator
    view.dataSource = context.coordinator
    return view
  }
  func updateUIView(_ view: UICollectionView, context: Context) {
    let source = context.coordinator
    source.owner = self
    guard source.last != selected else { return }
    let prior = source.last
    source.last = selected
    let path = IndexPath(item: selected, section: 0)
    for visible in view.indexPathsForVisibleItems where visible.item == prior || visible == path {
      if let cell = view.cellForItem(at: visible) { source.configure(cell, visible.item) }
    }
    DispatchQueue.main.async {
      guard source.last == selected, view.numberOfItems(inSection: 0) > selected else { return }
      view.scrollToItem(at: path, at: .centeredHorizontally, animated: false)
    }
  }
  final class Source: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
    var owner: Filmstrip
    var last: Int?
    init(_ owner: Filmstrip) { self.owner = owner }
    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int {
      owner.library.count
    }
    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
      owner.choose(path.item)
    }
    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath)
      -> UICollectionViewCell
    {
      let cell = view.dequeueReusableCell(withReuseIdentifier: "thumb", for: path)
      configure(cell, path.item)
      return cell
    }
    func configure(_ cell: UICollectionViewCell, _ index: Int) {
      let media = owner.library[index]
      let current = index == owner.selected
      cell.isAccessibilityElement = true
      cell.accessibilityLabel = "Item \(index+1)"
      cell.accessibilityTraits = current ? [.button, .selected] : .button
      cell.contentConfiguration = UIHostingConfiguration {
        MediaImage(media: media, small: true, chrome: .constant(true), zoomed: .constant(false))
          .id(media.key).frame(width: 29, height: current ? 50 : 40)
          .clipShape(RoundedRectangle(cornerRadius: 5))
          .overlay { if current { RoundedRectangle(cornerRadius: 5).stroke(.white, lineWidth: 2) } }
          .overlay(alignment: .bottomLeading) {
            if media.video { Image(systemName: "play.fill").font(.caption2).padding(3) }
          }
      }.margins(.all, 0)
    }
  }
}
