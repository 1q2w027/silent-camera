import Photos
import SwiftUI

/// The collection view asks for visible thumbnails only, even at the end of a large library.
struct Filmstrip: UIViewRepresentable {
  let library: Library
  let selected: Int
  let choose: (Int) -> Void

  func makeCoordinator() -> Source { Source(self) }
  func makeUIView(context: Context) -> StripView {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .horizontal
    layout.itemSize = CGSize(width: 23, height: 36)
    layout.minimumLineSpacing = 1
    layout.minimumInteritemSpacing = 0
    let view = StripView(frame: .zero, collectionViewLayout: layout)
    view.contentInsetAdjustmentBehavior = .never
    view.showsHorizontalScrollIndicator = false
    view.backgroundColor = .clear
    view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "thumb")
    view.delegate = context.coordinator
    view.dataSource = context.coordinator
    return view
  }
  func updateUIView(_ view: StripView, context: Context) {
    let source = context.coordinator
    source.owner = self
    guard source.last != selected else { return }
    let prior = source.last
    source.last = selected
    let path = IndexPath(item: selected, section: 0)
    for visible in view.indexPathsForVisibleItems where visible.item == prior || visible == path {
      if let cell = view.cellForItem(at: visible) { source.configure(cell, visible.item) }
    }
    view.selection = path
  }

  final class StripView: UICollectionView {
    var selection: IndexPath? {
      didSet {
        needsCentering = true
        setNeedsLayout()
      }
    }
    private var needsCentering = false

    override func layoutSubviews() {
      guard let layout = collectionViewLayout as? UICollectionViewFlowLayout, bounds.width > 0
      else { return super.layoutSubviews() }

      // Leave enough space to center even the first and last thumbnails.
      let inset = max(0, (bounds.width - layout.itemSize.width) / 2)
      if layout.sectionInset.left != inset {
        layout.sectionInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        needsCentering = true
      }
      super.layoutSubviews()
      guard needsCentering, let selection, selection.item < numberOfItems(inSection: 0),
        let attributes = layout.layoutAttributesForItem(at: selection)
      else { return }
      needsCentering = false
      contentOffset.x = attributes.center.x - bounds.width / 2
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
          .id(media.key).frame(width: 21, height: current ? 34 : 29)
          .clipShape(RoundedRectangle(cornerRadius: 3))
          .overlay { if current { RoundedRectangle(cornerRadius: 3).stroke(.black, lineWidth: 1) } }
          .overlay(alignment: .bottomLeading) {
            if media.video { Image(systemName: "play.fill").font(.caption2).padding(3) }
          }
      }.margins(.all, 0)
    }
  }
}
