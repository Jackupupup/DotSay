import Foundation
import zlib

public enum GzipError: Error, Equatable {
    case initializationFailed
    case compressionFailed(Int32)
    case decompressionFailed(Int32)
}

public enum GzipCodec {
    private static let maxDecompressedBytes = 16 * 1024 * 1024

    public static func compress(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16, // gzip header
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw GzipError.initializationFailed
        }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(64, data.count / 2 + 32))
        let chunkSize = 16384

        try data.withUnsafeBytes { inputBuffer in
            guard let baseAddress = inputBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
            stream.avail_in = uInt(data.count)

            var temp = [UInt8](repeating: 0, count: chunkSize)
            var status: Int32 = Z_OK
            repeat {
                temp.withUnsafeMutableBytes { outBuffer in
                    stream.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: temp[0..<produced])
                }
            } while status == Z_OK

            guard status == Z_STREAM_END else {
                throw GzipError.compressionFailed(status)
            }
        }

        return output
    }

    public static func decompress(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 32, // auto-detect zlib or gzip header
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw GzipError.initializationFailed
        }
        defer { inflateEnd(&stream) }

        var output = Data(capacity: max(64, data.count * 2))
        let chunkSize = 16384

        try data.withUnsafeBytes { inputBuffer in
            guard let baseAddress = inputBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
            stream.avail_in = uInt(data.count)

            var temp = [UInt8](repeating: 0, count: chunkSize)
            var status: Int32 = Z_OK
            repeat {
                temp.withUnsafeMutableBytes { outBuffer in
                    stream.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: temp[0..<produced])
                    guard output.count <= maxDecompressedBytes else {
                        throw GzipError.decompressionFailed(Z_MEM_ERROR)
                    }
                }
                if status == Z_STREAM_END {
                    break
                }
                guard status == Z_OK || status == Z_BUF_ERROR else {
                    throw GzipError.decompressionFailed(status)
                }
                if stream.avail_in == 0 && produced == 0 {
                    throw GzipError.decompressionFailed(Z_DATA_ERROR)
                }
            } while status != Z_STREAM_END
        }

        return output
    }
}
