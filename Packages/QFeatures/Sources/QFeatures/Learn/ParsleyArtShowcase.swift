import SwiftUI

/// A closed, opening and open leaf, then an idle and a growing vine. With `rive` they are drawn by the Rive runtime
/// (check on a device), otherwise by `StaticParsleyArt` (snapshot-stable).
public struct ParsleyArtShowcase: View {
    private let rive: Bool

    public init(rive: Bool = true) {
        self.rive = rive
    }

    public var body: some View {
        if rive {
            ParsleyArtGallery().riveParsleyArt()
        } else {
            ParsleyArtGallery()
        }
    }
}

private struct ParsleyArtGallery: View {
    @Environment(\.parsleyArt) private var art

    private static let leafSide: CGFloat = 120
    private static let vineShape = VineShape(startX: 40, startY: 8, length: 120, endOffsetX: 24)

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 12) {
                ForEach(LeafPose.allCases, id: \.self) { pose in
                    VStack(spacing: 4) {
                        art.leaf(pose: pose)
                            .frame(width: Self.leafSide, height: Self.leafSide)
                        Text(String(describing: pose)).font(.caption)
                    }
                }
            }
            HStack(spacing: 24) {
                ForEach([VinePose.idle, VinePose.growing], id: \.self) { pose in
                    VStack(spacing: 4) {
                        art.vine(pose: pose, shape: Self.vineShape)
                            .frame(width: 100, height: 140)
                        Text(String(describing: pose)).font(.caption)
                    }
                }
            }
        }
        .padding()
    }
}

#Preview("Rive") {
    ParsleyArtShowcase(rive: true)
}

#Preview("Static") {
    ParsleyArtShowcase(rive: false)
}
