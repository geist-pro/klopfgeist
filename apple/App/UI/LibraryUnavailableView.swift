import SwiftUI

/// Shown instead of the library when its store cannot be opened (storage full, or a store written by a
/// newer Klopfgeist). Nothing is changed meanwhile: an empty library in its place would hide every comment,
/// and tidying up against it would remove the books' folders.
struct LibraryUnavailableView: View {
  let message: String

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "exclamationmark.triangle")
        .font(.largeTitle)
        .accessibilityHidden(true)
      Text("Klopfgeist could not open your library")
        .font(.title2.weight(.semibold))
        .multilineTextAlignment(.center)
      Text("Your books and comments are still on this device, and nothing was changed. Free some storage, or update Klopfgeist, then open it again.")
        .multilineTextAlignment(.center)
      Text(message)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .textSelection(.enabled)
    }
    .padding(32)
    .frame(maxWidth: 520)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
