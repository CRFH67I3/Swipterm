#if DEBUG || SIDELOAD
    import AppleArchive
    import Foundation
    import SwiptermDarwin
    import System

    actor DarwinSystemInstaller {
        private let directory: URL
        private var root = DarwinSystem.rootURL

        init(directory: URL) {
            self.directory = directory
        }

        func install() throws -> URL {
            if let root {
                return root
            }
            guard let archive = Bundle.main.url(forResource: "darwin-system", withExtension: "aar") else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [
                    NSFilePathErrorKey: "darwin-system.aar",
                    NSDebugDescriptionErrorKey: "Bundle.main has no Darwin system archive",
                ])
            }
            guard let versionFile = Bundle.main.url(forResource: "darwin-system", withExtension: "version") else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [
                    NSFilePathErrorKey: "darwin-system.version",
                    NSDebugDescriptionErrorKey: "Bundle.main has no Darwin system version file",
                ])
            }
            let version = try String(contentsOf: versionFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !version.isEmpty else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [
                    NSFilePathErrorKey: versionFile.path,
                    NSDebugDescriptionErrorKey: "The Darwin system version is empty",
                ])
            }
            let fileManager = FileManager.default
            try fileManager.createDirectoryExcludedFromBackup(at: directory)
            for item in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where item.lastPathComponent != version {
                try fileManager.removeItem(at: item)
            }
            let root = directory.appendingPathComponent(version, isDirectory: true)
            if !fileManager.fileExists(atPath: root.path) {
                let staging = directory.appendingPathComponent(".installing", isDirectory: true)
                try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
                try Self.extract(archive, to: staging)
                try fileManager.moveItem(at: staging, to: root)
            }
            self.root = root
            return root
        }

        private static func extract(_ archive: URL, to directory: URL) throws {
            let file = try FileHandle(forReadingFrom: archive)
            let descriptor = FileDescriptor(rawValue: file.fileDescriptor)
            try ArchiveByteStream.withFileStream(fd: descriptor, automaticClose: false) { input in
                try ArchiveByteStream.withDecompressionStream(readingFrom: input) { decompression in
                    try ArchiveStream.withDecodeStream(readingFrom: decompression) { decoder in
                        try ArchiveStream.withExtractStream(extractingTo: FilePath(directory.path)) { extraction in
                            _ = try ArchiveStream.process(readingFrom: decoder, writingTo: extraction)
                        }
                    }
                }
            }
            try file.close()
        }
    }

    nonisolated extension FileManager {
        func createDirectoryExcludedFromBackup(at url: URL) throws {
            var url = url
            try createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
    }
#endif
