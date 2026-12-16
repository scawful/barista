import Darwin
import Foundation

/// A short, nonblocking read-modify-write for local files shared by Files and
/// the agent. Lock the original inode through replacement. An editor ignoring
/// the lock may still race the final rename, so also check its bytes and path.
enum LocalFileEdit {
  enum Failure: LocalizedError {
    case changed(String)
    case notRegular(String)

    var errorDescription: String? {
      switch self {
      case .changed(let name): return "\(name) is busy or changed on disk. Try again after the other save finishes."
      case .notRegular(let name): return "Restore \(name) as a regular file before editing it."
      }
    }
  }

  static func update(_ file: URL, checkSize: (Int) throws -> Void = { _ in },
                     _ transform: (Data) throws -> Data) throws {
    let name = file.lastPathComponent
    let fd = open(file.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { _ = close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      if errno == EWOULDBLOCK { throw Failure.changed(name) }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    var original = stat()
    guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
          let count = Int(exactly: original.st_size), count >= 0, count < Int.max else {
      throw Failure.notRegular(name)
    }
    try checkSize(count)
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    let bytes = try handle.read(upToCount: count + 1) ?? Data()
    guard bytes.count == count else { throw Failure.changed(name) }
    let output = try transform(bytes)
    try checkSize(output.count)

    try handle.seek(toOffset: 0)
    var current = stat()
    guard (try handle.read(upToCount: count + 1) ?? Data()) == bytes,
          lstat(file.path, &current) == 0,
          current.st_dev == original.st_dev, current.st_ino == original.st_ino else {
      throw Failure.changed(name)
    }
    if output != bytes { try output.write(to: file, options: .atomic) }
  }
}
