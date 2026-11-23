import Foundation

/// Sequential write then read of one temporary file, bypassing the file cache. The file is removed afterwards.
enum Benchmark {
    struct Result { var writeMBs: Double; var readMBs: Double }
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    static func run(directory: String, bytes: Int = 2 << 30, progress: @escaping (String, Double) -> Void) throws -> Result {
        let chunk = 16 << 20
        var raw: UnsafeMutableRawPointer?
        guard posix_memalign(&raw, 16384, chunk) == 0, let buf = raw else { throw Failure.message("Out of memory.") }
        defer { free(buf) }
        arc4random_buf(buf, chunk)   // incompressible, so SSD controllers can't cheat

        let path = (directory as NSString).appendingPathComponent(".drivemanager-speedtest-\(UUID().uuidString).bin")
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw Failure.message("Can't write a test file there: \(String(cString: strerror(errno))).") }
        defer { unlink(path) }
        _ = fcntl(fd, F_NOCACHE, 1)

        var t = DispatchTime.now()
        var done = 0
        while done < bytes {
            let n = write(fd, buf, min(chunk, bytes - done))
            if n <= 0 { close(fd); throw Failure.message("Write failed: \(String(cString: strerror(errno))).") }
            done += n
            progress("Writing", Double(done) / Double(bytes))
        }
        _ = fcntl(fd, F_FULLFSYNC)
        close(fd)
        let w = Double(bytes) / 1e6 / (Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9)

        let rfd = open(path, O_RDONLY)
        guard rfd >= 0 else { throw Failure.message("Can't read the test file back.") }
        _ = fcntl(rfd, F_NOCACHE, 1)
        t = DispatchTime.now()
        done = 0
        while done < bytes {
            let n = read(rfd, buf, chunk)
            if n <= 0 { break }
            done += n
            progress("Reading", Double(done) / Double(bytes))
        }
        close(rfd)
        guard done == bytes else { throw Failure.message("Read back only \(done) of \(bytes) bytes.") }
        let r = Double(bytes) / 1e6 / (Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9)
        return Result(writeMBs: w, readMBs: r)
    }
}
