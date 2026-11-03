import Foundation

enum StorageCleanup {
    struct Report: Sendable {
        var cacheBytes: Int64 = 0
        var orphanBytes: Int64 = 0
        var photoBytes: Int64 = 0
        var failures = 0
        var reclaimable: Int64 { cacheBytes + orphanBytes }
    }
    static func process(cache: URL, photos: URL, references: Set<String>, clear: Bool, now: Date = Date()) -> Report {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var report = Report()
        // 自有缓存目录可全部再生；不遍历 Documents 或系统临时目录。
        if let enumerator = fm.enumerator(at: cache, includingPropertiesForKeys: keys) {
            for case let file as URL in enumerator {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let size = Int64(values.fileSize ?? 0)
                if clear {
                    do { try fm.removeItem(at: file); report.cacheBytes += size }
                    catch { report.failures += 1 }
                } else { report.cacheBytes += size }
            }
        }
        if let files = try? fm.contentsOfDirectory(at: photos, includingPropertiesForKeys: keys) {
            for file in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let size = Int64(values.fileSize ?? 0)
                report.photoBytes += size
                guard file.pathExtension.lowercased() == "jpg", !references.contains(file.lastPathComponent),
                      let modified = values.contentModificationDate, now.timeIntervalSince(modified) >= 86400 else { continue }
                if clear {
                    do { try fm.removeItem(at: file); report.orphanBytes += size; report.photoBytes -= size }
                    catch { report.failures += 1 }
                } else { report.orphanBytes += size }
            }
        }
        return report
    }

}
