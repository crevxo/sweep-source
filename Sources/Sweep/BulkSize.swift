import Darwin
import Foundation

/// Measures a folder with getattrlistbulk, which returns a whole directory's names, types
/// and allocated sizes in one system call per batch. Asking for resource values one file at
/// a time costs a lookup per file; on cache folders full of small files this is several
/// times faster.
///
/// Counts what `FileUtils.sizeByEnumeration` counts: every regular file's allocated size
/// (all forks), descending into packages such as .app bundles, and never following
/// symbolic links.
enum BulkSize {
    /// The folder's total, or nil when the bulk reader cannot give a true one, so the caller
    /// can fall back to the slower walk. Subfolders Sweep has no access to are skipped, as the
    /// walk skips them; any other failure would leave the total short, so it returns nil.
    ///
    /// One folder is open at a time. Keeping each parent open while its children were read
    /// used up the 256 files an app may have open when deep folders were measured in parallel.
    static func directory(at path: String, deadline: Date? = nil) -> Int64? {
        var state = State(deadline: deadline)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        var total: Int64 = 0
        var pending = [path]
        var isRoot = true
        while let folder = pending.popLast(), !state.stopped {
            switch read(folder, buffer, &state) {
            case .success(let contents):
                total += contents.bytes
                for name in contents.subfolders { pending.append(folder + "/" + name) }
            case .failure(let error):
                // Gone, replaced by a link, or off limits. The walk counts nothing there either.
                guard !isRoot, [EACCES, EPERM, ENOENT, ENOTDIR, ELOOP].contains(error.code) else { return nil }
            }
            isRoot = false
        }
        return total
    }

    private struct ReadError: Error { let code: Int32 }

    private struct State {
        let deadline: Date?
        var checked = 0
        var stopped = false

        mutating func shouldStop() -> Bool {
            if stopped { return true }
            checked += 1
            if checked % 256 == 0 {
                if ScanWork.isCancelled { stopped = true }
                if let deadline, Date() > deadline { stopped = true }
            }
            return stopped
        }
    }

    private static let bufferSize = 128 * 1024

    /// The files directly inside one folder, summed, and the names of its subfolders.
    private static func read(_ path: String, _ buffer: UnsafeMutableRawPointer,
                             _ state: inout State) -> Result<(bytes: Int64, subfolders: [String]), ReadError> {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .failure(ReadError(code: errno)) }
        defer { close(fd) }

        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(bitPattern: Int32(bitPattern: UInt32(ATTR_CMN_RETURNED_ATTRS)))
            | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        list.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)

        var total: Int64 = 0
        var subdirectories: [String] = []

        reading: while !state.stopped {
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, 0)
            if count == 0 { break }   // the end of the folder
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(ReadError(code: errno))
            }

            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                if state.shouldStop() { break reading }
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                var field = entry + MemoryLayout<UInt32>.size
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size

                var name: String?
                if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                    let reference = field.loadUnaligned(as: attrreference_t.self)
                    name = String(cString: (field + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                    field += MemoryLayout<attrreference_t>.size
                }
                var type: UInt32 = 0
                if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
                    type = field.loadUnaligned(as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }
                if type == VREG.rawValue, returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
                    total += Int64(field.loadUnaligned(as: off_t.self))
                } else if type == VDIR.rawValue, let name {
                    subdirectories.append(name)
                }
                entry += length
            }
        }

        return .success((total, subdirectories))
    }
}
