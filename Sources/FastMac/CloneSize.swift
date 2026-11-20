import Foundation

/// APFS clones (`cp -c`, `clonefile(2)`, Chrome's `code_sign_clone` copies, Time Machine
/// local snapshots of an app bundle) share data blocks with another file. `st_blocks`
/// counts every shared block for every file, so a folder of clones looks as large as the
/// original many times over, while deleting it frees almost nothing.
///
/// `ATTR_CMNEXT_PRIVATESIZE` is the number of bytes that belong to this file alone, the
/// bytes that really go back to the disk when only this file is deleted. It is the right
/// number for "would free", and a lower bound: two clones that are both inside the folder
/// being deleted each report their shared blocks as not private, so a folder holding every
/// copy of a clone set under-reports what deleting it frees. FastMac prefers that error to
/// promising space that never comes back.
///
/// There is no clone flag in `stat`, so the only way to know is one `getattrlist` call per
/// file (about as costly as the `lstat` the scanners already make). To keep a whole-Mac scan
/// fast the call is made only for files at or above `minimumBytes`; smaller files keep
/// their allocated size. At 4 MiB that is about 1% of the files and, on the machine this was
/// tuned on, three quarters of the shared bytes a 1 MiB cutoff finds (359 of 472 MiB); a
/// 1 MiB cutoff cost a few percent of scan time that was lost in run-to-run noise either way.
enum CloneSize {
    /// Files smaller than this are never asked; their allocated size is used as is.
    static let minimumBytes: Int64 = 4 << 20

    /// Bytes only this file owns, or nil when the volume cannot say (not APFS, no access).
    /// `name` is resolved against `dirfd`; pass `AT_FDCWD` with a full path. Symlinks are
    /// never followed.
    static func privateBytes(dirfd: Int32, name: String) -> Int64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        // Layout: u32 length, then the off_t, packed with no padding.
        var raw = [UInt8](repeating: 0, count: 16)
        let r = raw.withUnsafeMutableBytes {
            getattrlistat(dirfd, name, &list, $0.baseAddress, $0.count,
                          UInt(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
        }
        guard r == 0 else { return nil }
        return raw.withUnsafeBytes { buf in
            let length = buf.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            guard length >= 12 else { return nil }
            let value = buf.loadUnaligned(fromByteOffset: 4, as: Int64.self)
            return value >= 0 ? value : nil
        }
    }

    static func privateBytes(path: String) -> Int64? {
        privateBytes(dirfd: AT_FDCWD, name: path)
    }

    /// What deleting just this file would free. Small files, and anything the volume
    /// cannot answer for, keep `allocated`; the result never exceeds `allocated`.
    static func reclaimable(allocated: Int64, dirfd: Int32 = AT_FDCWD, name: String) -> Int64 {
        guard allocated >= minimumBytes, let owned = privateBytes(dirfd: dirfd, name: name)
        else { return allocated }
        return min(allocated, owned)
    }
}
