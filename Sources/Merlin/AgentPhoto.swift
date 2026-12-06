import AppKit
import ImageIO
import os
import SwiftUI
import UniformTypeIdentifiers

// Round 16, slice 3: an agent may show the user's own picture instead of its drawn character. The picture is made
// small and clean here (a centred square, at most 256 px, PNG, no metadata), saved by the store
// (`AgentBots.setPhoto`) only from the agent's sheet, and drawn in a circle. It never goes to a model.

/// The pure picture step: source bytes → a square PNG of at most 256 px with no metadata, or why not.
enum AgentPhotoImage {
    static let maxSourceBytes = 25 * 1024 * 1024
    static let maxSide = 256
    /// The longest side the decoder may produce on the way (a very long, thin picture).
    static let maxDecodeSide = 8192
    /// Repair 3a: the most pixels a source may have (its header is read before any decode).
    static let maxSourcePixels = 50_000_000
    /// Tests: how many pictures were decoded, whether the last decode ran on the main thread, and how many files were opened.
    /// Repair 5a: written on the main thread and in the decode task, so they sit behind one lock.
    private struct Counters { var decodes = 0, decodedOnMain = false, fileReads = 0 }
    private static let counters = OSAllocatedUnfairLock(initialState: Counters())
    static var decodes: Int {
        get { counters.withLock { $0.decodes } }
        set { counters.withLock { $0.decodes = newValue } }
    }
    static var decodedOnMain: Bool {
        get { counters.withLock { $0.decodedOnMain } }
        set { counters.withLock { $0.decodedOnMain = newValue } }
    }
    static var fileReads: Int {
        get { counters.withLock { $0.fileReads } }
        set { counters.withLock { $0.fileReads = newValue } }
    }

    enum Failure: Error, Equatable {
        case tooBig, tooManyPixels, notAPicture, notSaved

        /// The sheet's line under the picture.
        var line: String {
            switch self {
            case .tooBig: return "That picture is over 25 MB. Choose a smaller one."
            case .tooManyPixels: return "That picture is over 50 megapixels. Choose a smaller one."
            case .notAPicture: return "That file isn't a picture Merlin can read."
            case .notSaved: return "Merlin couldn't save the picture."
            }
        }
    }

    /// The source types Merlin reads (others, such as RAW, PSD, EXR, TGA or PDF, are refused before any decode).
    static let allowedTypes: Set<String> = [UTType.png, .jpeg, .heic, .gif, .tiff, .webP].reduce(into: []) { $0.insert($1.identifier) }

    /// A file: only a regular file of known size, checked before it is opened; then at most `maxSourceBytes` + 1 bytes
    /// are read (a file that grew past the cap is refused too).
    static func prepare(fileAt url: URL) -> Result<Data, Failure> {
        let url = url.resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true,
              let size = values.fileSize else { return .failure(.notAPicture) }
        guard size <= maxSourceBytes else { return .failure(.tooBig) }
        guard let data = readAtMost(maxSourceBytes + 1, from: url) else { return .failure(.notAPicture) }
        return prepare(data)
    }

    /// At most `limit` bytes of a file (nil: it could not be opened or read).
    static func readAtMost(_ limit: Int, from url: URL) -> Data? {
        counters.withLock { $0.fileReads += 1 }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do { return try handle.read(upToCount: limit) ?? Data() } catch { return nil }
    }

    /// "Choose picture…": the picture step on a background task (a big picture never stalls the window); `done` runs
    /// on the main thread.
    static func prepareInBackground(fileAt url: URL, done: @escaping @MainActor @Sendable (Result<Data, Failure>) -> Void) {
        Task.detached(priority: .userInitiated) {
            let r = AgentPhotoImage.prepare(fileAt: url)
            await MainActor.run { done(r) }
        }
    }

    static func prepare(_ data: Data) -> Result<Data, Failure> {
        guard data.count <= maxSourceBytes else { return .failure(.tooBig) }
        // The type and the pixel size come from the header only; nothing is decoded until both pass.
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return .failure(.notAPicture) }
        // ImageIO decodes a PNG whole before it scales it, so this cap is the real bound on memory and time.
        guard w <= maxSourcePixels / h else { return .failure(.tooManyPixels) }
        // Decode just big enough that the short side keeps 256 px (never larger than the source); the transform
        // turns the picture upright (EXIF orientation).
        let long = max(w, h), short = min(w, h)
        let decodeSide = min(long, maxDecodeSide, Int((Double(long) * Double(maxSide) / Double(short)).rounded(.up)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, decodeSide),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let onMain = Thread.isMainThread
        counters.withLock { $0.decodes += 1; $0.decodedOnMain = onMain }
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .failure(.notAPicture) }
        let side = min(decoded.width, decoded.height)
        let crop = CGRect(x: (decoded.width - side) / 2, y: (decoded.height - side) / 2, width: side, height: side)
        guard side > 0, let square = decoded.cropping(to: crop) else { return .failure(.notAPicture) }
        let out = min(side, maxSide)
        // A fresh sRGB bitmap: only pixels go on (no colour profile quirks, no metadata).
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: out, height: out, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .failure(.notAPicture) }
        ctx.interpolationQuality = .high
        ctx.draw(square, in: CGRect(x: 0, y: 0, width: out, height: out))
        guard let clean = ctx.makeImage() else { return .failure(.notAPicture) }
        let png = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { return .failure(.notAPicture) }
        CGImageDestinationAddImage(dest, clean, nil)
        guard CGImageDestinationFinalize(dest), let stripped = stripMetadata(png as Data) else { return .failure(.notAPicture) }
        return .success(stripped)
    }

    /// Repair 3a: a saved picture (avatars/<id>.png) for drawing: a regular file (never a link) of at most 1 MB, and
    /// only the shape Merlin writes (a square PNG of at most 256 px, checked from the header before any decode). Nil
    /// otherwise (the drawn character shows), so a big picture there never decodes on the main thread.
    static let maxSavedBytes = 1024 * 1024
    static func savedImage(fileAt url: URL) -> NSImage? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int, size <= maxSavedBytes,
              let data = readAtMost(maxSavedBytes + 1, from: url), isPrepared(data),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// Repair 3a: bytes the sheet holds are the picture step's output (a square PNG of at most 256 px); checked from the
    /// header only, so Save never decodes the picture a second time.
    static func isPrepared(_ png: Data) -> Bool {
        guard png.count <= maxSavedBytes, let source = CGImageSourceCreateWithData(png as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        return w == h && w > 0 && w <= maxSide
    }

    /// The PNG writer adds an eXIf chunk of its own (colour space and size, nothing from the source). This drops every
    /// metadata chunk (eXIf, text, time); nil if the bytes are not a well-formed PNG.
    static func stripMetadata(_ png: Data) -> Data? {
        let bytes = [UInt8](png), signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count > 8, Array(bytes[0..<8]) == signature else { return nil }
        let drop: Set<String> = ["eXIf", "tEXt", "iTXt", "zTXt", "tIME"]
        var out = Data(signature), i = 8
        while i + 12 <= bytes.count {
            let length = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            let end = i + 12 + length
            guard length >= 0, end <= bytes.count else { return nil }
            let type = String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self)
            if !drop.contains(type) { out.append(contentsOf: bytes[i..<end]) }
            i = end
            if type == "IEND" { return out }
        }
        return nil
    }
}

extension AgentPhotoImage {
    /// A generated picture (two colour bands and a mark off centre) as PNG, for tests and still pictures: never a
    /// real picture of anyone.
    static func testPattern(width: Int, height: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(CGColor(red: 0.95, green: 0.6, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: width / 2 - 10, y: height / 2 - 10, width: 20, height: 20))
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

/// What the sheet holds until Save or Create (Cancel changes nothing on disk).
enum AgentPhotoEdit: Equatable {
    case unchanged
    /// The prepared PNG and its image (for the sheet's preview).
    case set(Data, NSImage)
    case removed

    static func == (a: AgentPhotoEdit, b: AgentPhotoEdit) -> Bool {
        switch (a, b) {
        case (.unchanged, .unchanged), (.removed, .removed): return true
        case (.set(let x, _), .set(let y, _)): return x == y
        default: return false
        }
    }

    /// The picture the sheet shows: the chosen one, none, or the one already saved.
    func shown(saved: NSImage?) -> NSImage? {
        switch self {
        case .unchanged: return saved
        case .set(_, let image): return image
        case .removed: return nil
        }
    }
}

/// The open panel behind "Choose picture…": images only. Runs only in a normal launch (tests and still pictures get
/// nil); tests replace it.
enum AgentPhotoPicker {
    nonisolated(unsafe) static var choose: () -> URL? = {
        guard Migration.isNormalLaunch(CommandLine.arguments) else { return nil }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a picture for this agent"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// The agents' pictures for the views in the Agents window (set at its root). Its version changes when a picture is
/// saved or removed, so every picture redraws.
struct AgentPhotoBook: Equatable {
    weak var store: AgentBots?
    var version = 0

    static func == (a: AgentPhotoBook, b: AgentPhotoBook) -> Bool { a.store === b.store && a.version == b.version }

    func photo(_ id: UUID) -> NSImage? { store?.photo(id) }
}

private struct AgentPhotoBookKey: EnvironmentKey {
    static let defaultValue = AgentPhotoBook()
}

extension EnvironmentValues {
    var agentPhotos: AgentPhotoBook {
        get { self[AgentPhotoBookKey.self] }
        set { self[AgentPhotoBookKey.self] = newValue }
    }
}
