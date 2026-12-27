import Foundation

/// Теги Ogg: Vorbis Comment из OpusTags или из второго заголовка Vorbis.
/// Обложка — METADATA_BLOCK_PICTURE (base64 блока PICTURE FLAC).
/// Для Opus громкость задают R128_TRACK_GAIN/R128_ALBUM_GAIN (Q7.8 дБ к −23 LUFS после
/// усиления заголовка); в шкалу ReplayGain с целью −18 LUFS они переводятся сдвигом +5 дБ.
enum OggTag {
    private static let maxMetadataPacketSize = min(AudioMetadataFile.maximumMetadata, OggPacketCursor.maximumPacket)
    private static let maxEncodedPicture = AudioArtwork.maximumSize * 4 / 3 + 4096

    static func read(_ url: URL, includeArtwork: Bool) throws -> AudioMetadata {
        let reader = try OggFileReader(url: url)
        let info: OggStreamInfo
        do {
            info = try OggStreamInfo.read(reader, includeLastGranule: false)
        } catch OggFailure.unsupportedStream {
            throw AudioMetadataFile.Failure.unsupportedLayout
        } catch {
            throw AudioMetadataFile.Failure.damaged
        }
        let packet = info.headers[1]
        let prefix = info.codec == .opus ? 8 : 7
        guard packet.count >= prefix else { throw AudioMetadataFile.Failure.damaged }
        // У Vorbis после комментариев идёт бит кадрирования, у Opus могут следовать двоичные данные.
        let comment = try VorbisComment(Data(packet.dropFirst(prefix)), allowTrailing: true)
        return metadata(comment, codec: info.codec, includeArtwork: includeArtwork)
    }

    static func write(_ edit: AudioTagEdit, source: URL, destination: URL) throws {
        let reader = try OggFileReader(url: source)
        let stream: OggStreamInfo
        do {
            stream = try OggStreamInfo.read(reader)
        } catch OggFailure.unsupportedStream {
            throw AudioMetadataFile.Failure.unsupportedLayout
        } catch {
            throw AudioMetadataFile.Failure.damaged
        }

        let packet = stream.headers[1]
        let prefix = packet.prefix(stream.codec == .opus ? 8 : 7)
        let commentData = Data(packet.dropFirst(prefix.count))
        let (comment, commentLength) = try VorbisComment.decodePrefix(commentData)
        let tail = commentData.dropFirst(commentLength)
        if stream.codec == .vorbis, tail.first.map({ $0 & 1 != 0 }) != true {
            throw AudioMetadataFile.Failure.damaged
        }

        var values = comment.values.filter { entry in
            guard let key = VorbisComment.rawKey(entry) else { return true }
            if stream.codec == .opus, edit.replayGain != nil,
               key == "R128_TRACK_GAIN" || key == "R128_ALBUM_GAIN" { return false }
            guard edit.changesArtwork, key == "METADATA_BLOCK_PICTURE" else { return true }
            if case .remove = edit.artwork { return false }
            guard entry.count <= maxEncodedPicture + key.utf8.count + 1,
                  let (_, text) = VorbisComment.split(entry),
                  let picture = Data(base64Encoded: text, options: .ignoreUnknownCharacters), picture.count >= 4 else {
                return true
            }
            return !picture.starts(with: [0, 0, 0, 3])
        }
        if case .replace(let artwork) = edit.artwork {
            let picture = pictureBlock(artwork).base64EncodedString()
            values.append(Data("METADATA_BLOCK_PICTURE=\(picture)".utf8))
        }
        var replayGain = edit.replayGain
        if stream.codec == .opus, let gain = replayGain {
            // Усиление Opus хранится в Q7.8 дБ относительно −23 LUFS согласно RFC 7845.
            // Пики остаются в отдельных полях: у Opus R128 таких полей нет.
            for (key, value) in [("R128_TRACK_GAIN", gain.trackGain), ("R128_ALBUM_GAIN", gain.albumGain)] {
                if let value = value {
                    let scaled = Int(((value - 5) * 256).rounded())
                    values.append(Data("\(key)=\(scaled)".utf8))
                }
            }
            replayGain?.trackGain = nil
            replayGain?.albumGain = nil
        }
        var updated = Data(prefix)
        updated.append(VorbisComment(vendor: comment.vendor, values: values).updated(edit.fields, replayGain: replayGain))
        updated.append(tail)
        guard updated.count <= maxMetadataPacketSize else { throw AudioMetadataFile.Failure.tooLarge }

        // Переформатируем только страницы второго пакета. Гранулы, номера других
        // потоков и байты всех остальных пакетов сохраняются, включая chained Ogg.
        let boundary = try commentBoundary(reader, serial: stream.serial)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: destination)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.copyTagBytes(from: 0, count: boundary.first.offset, to: output)

        var sequence = boundary.first.sequence
        let initialLacing = Array(boundary.first.lacing.prefix(boundary.startSegment))
        if !initialLacing.isEmpty {
            let length = initialLacing.reduce(0) { $0 + Int($1) }
            try writePage(serial: stream.serial, sequence: sequence, flags: boundary.first.flags & 3,
                          granule: 0, lacing: initialLacing, body: boundary.first.body.prefix(length), to: output)
            sequence &+= 1
        }

        var bodyOffset = 0
        var lacing = [UInt8](repeating: 255, count: updated.count / 255)
        lacing.append(UInt8(updated.count % 255))
        for start in stride(from: 0, to: lacing.count, by: 255) {
            let end = min(start + 255, lacing.count)
            let pieces = Array(lacing[start..<end])
            let length = pieces.reduce(0) { $0 + Int($1) }
            try writePage(serial: stream.serial, sequence: sequence, flags: start == 0 ? 0 : 1,
                          granule: end == lacing.count ? 0 : -1, lacing: pieces,
                          body: updated[bodyOffset..<bodyOffset + length], to: output)
            bodyOffset += length
            sequence &+= 1
        }

        var offset = boundary.first.end
        while offset < boundary.last.offset {
            let page = try requiredPage(reader, at: offset)
            if page.serial != stream.serial {
                try output.write(contentsOf: reader.bytes(at: offset, count: page.size))
            }
            offset = page.end
        }
        let finalLacing = Array(boundary.last.lacing.dropFirst(boundary.endSegment))
        if !finalLacing.isEmpty {
            let length = finalLacing.reduce(0) { $0 + Int($1) }
            let granule = finalLacing.contains(where: { $0 < 255 }) ? boundary.last.granule : -1
            try writePage(serial: stream.serial, sequence: sequence, flags: boundary.last.flags & 4,
                          granule: granule, lacing: finalLacing, body: boundary.last.body.suffix(length), to: output)
            sequence &+= 1
        }

        offset = boundary.last.end
        while offset < reader.size {
            let page = try requiredPage(reader, at: offset)
            if page.serial == stream.serial {
                if page.sequence == sequence { break } // Нумерация совпала, дальше можно копировать блоками.
                try writePage(serial: page.serial, sequence: sequence, flags: page.flags,
                              granule: page.granule, lacing: page.lacing, body: page.body, to: output)
                sequence &+= 1
                offset = page.end
                if page.endsStream { break }
            } else {
                try output.write(contentsOf: reader.bytes(at: offset, count: page.size))
                offset = page.end
            }
        }
        try input.copyTagBytes(from: offset, count: reader.size - offset, to: output)
        try output.synchronize()
        try output.close()
    }

    private static func pictureBlock(_ artwork: AudioArtwork) -> Data {
        var data = Data()
        data.appendTagInteger(3, bytes: 4) // Передняя обложка.
        data.appendTagInteger(artwork.mime.utf8.count, bytes: 4)
        data.append(contentsOf: artwork.mime.utf8)
        data.appendTagInteger(0, bytes: 4) // Описание.
        data.appendTagInteger(Int(artwork.width), bytes: 4)
        data.appendTagInteger(Int(artwork.height), bytes: 4)
        data.appendTagInteger(0, bytes: 4) // Глубина цвета неизвестна.
        data.appendTagInteger(0, bytes: 4) // Размер палитры.
        data.appendTagInteger(artwork.data.count, bytes: 4)
        data.append(artwork.data)
        return data
    }

    private static func commentBoundary(_ reader: OggFileReader, serial: UInt32) throws
        -> (first: OggPage, startSegment: Int, last: OggPage, endSegment: Int) {
        var offset: UInt64 = 0
        var packet = 0
        var beginning: (OggPage, Int)?
        while offset < reader.size {
            let page = try requiredPage(reader, at: offset)
            offset = page.end
            guard page.serial == serial else { continue }
            for (index, lace) in page.lacing.enumerated() {
                if packet == 1, beginning == nil { beginning = (page, index) }
                guard lace < 255 else { continue }
                if packet == 1, let (first, start) = beginning {
                    guard !page.endsStream || index + 1 < page.lacing.count else {
                        throw AudioMetadataFile.Failure.damaged
                    }
                    return (first, start, page, index + 1)
                }
                packet += 1
            }
        }
        throw AudioMetadataFile.Failure.damaged
    }

    private static func requiredPage(_ reader: OggFileReader, at offset: UInt64) throws -> OggPage {
        do {
            if let page = try reader.page(at: offset) { return page }
        } catch is OggFailure {
            throw AudioMetadataFile.Failure.damaged
        }
        throw AudioMetadataFile.Failure.damaged
    }

    private static func writePage(serial: UInt32, sequence: UInt32, flags: UInt8, granule: Int64,
                                  lacing: [UInt8], body: Data, to output: FileHandle) throws {
        var data = OggPage.capture
        data.append(contentsOf: [0, flags])
        data.appendTagInteger(Int(truncatingIfNeeded: granule), bytes: 8, littleEndian: true)
        data.appendTagInteger(Int(serial), bytes: 4, littleEndian: true)
        data.appendTagInteger(Int(sequence), bytes: 4, littleEndian: true)
        data.append(OggPage.zeroCRC)
        data.append(UInt8(lacing.count))
        data.append(contentsOf: lacing)
        data.append(body)
        let crc = OggCRC.checksum(data)
        for index in 0..<4 { data[22 + index] = UInt8(truncatingIfNeeded: crc >> (8 * index)) }
        try output.write(contentsOf: data)
    }

    static func metadata(_ comment: VorbisComment, codec: OggCodec, includeArtwork: Bool) -> AudioMetadata {
        var result = AudioMetadata()
        var loudness = ReplayGainValues()
        var cover: AudioArtwork?
        var firstPicture: AudioArtwork?
        for value in comment.values {
            if !includeArtwork, VorbisComment.rawKey(value) == "METADATA_BLOCK_PICTURE" { continue }
            guard let (key, text) = VorbisComment.split(value) else { continue }
            if let field = VorbisComment.field(for: key), result.fields[field] == nil { result.fields[field] = text }
            result.replayGain.readTag(key, value: text)
            if codec == .opus { readR128(key, text, into: &loudness) }
            if includeArtwork, key == "METADATA_BLOCK_PICTURE", cover == nil,
               text.utf8.count <= maxEncodedPicture,
               let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
               let (type, artwork) = try? FLACTag.picture(data) {
                if type == 3 { cover = artwork } else if firstPicture == nil { firstPicture = artwork }
            }
        }
        if codec == .opus {
            // R128 — штатный для Opus способ; REPLAYGAIN_* остаются запасным вариантом.
            if let gain = loudness.trackGain { result.replayGain.trackGain = gain }
            if let gain = loudness.albumGain { result.replayGain.albumGain = gain }
        }
        result.artwork = cover ?? firstPicture
        return result
    }

    private static func readR128(_ key: String, _ text: String, into values: inout ReplayGainValues) {
        let tag: ReplayGainValues.Tag
        switch key {
        case "R128_TRACK_GAIN": tag = .trackGain
        case "R128_ALBUM_GAIN": tag = .albumGain
        default: return
        }
        guard values[tag] == nil, let raw = Int(text.trimmingCharacters(in: .whitespaces)),
              (-32768...32767).contains(raw) else { return }
        values[tag] = Double(raw) / 256 + 5
    }
}
