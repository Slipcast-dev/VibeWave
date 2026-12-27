import AudioToolbox
import Foundation

/// Теги MPEG-4 в совместимых с iTunes контейнерах. Объекты Core Foundation,
/// возвращённые свойствами AudioFile, принадлежат вызывающей стороне.
enum MPEG4Metadata {
    static func read(_ url: URL, includeArtwork: Bool) throws -> AudioMetadata {
        var handle: AudioFileID?
        let status = AudioFileOpenURL(url as CFURL, .readPermission, 0, &handle)
        guard status == noErr, let file = handle else { throw AudioMetadataFile.Failure.unsupportedLayout }
        defer { AudioFileClose(file) }

        var metadata = AudioMetadata()
        if let info: CFDictionary = readProperty(kAudioFilePropertyInfoDictionary, from: file) {
            let values = info as NSDictionary
            let keys: [AudioTagField: String] = [
                .title: kAFInfoDictionary_Title, .artist: kAFInfoDictionary_Artist,
                .album: kAFInfoDictionary_Album, .genre: kAFInfoDictionary_Genre,
                .year: kAFInfoDictionary_Year, .track: kAFInfoDictionary_TrackNumber,
                .comment: kAFInfoDictionary_Comments
            ]
            for (field, key) in keys {
                if let text = values[key] as? String, !text.isEmpty { metadata.fields[field] = text }
                else if let number = values[key] as? NSNumber { metadata.fields[field] = number.stringValue }
            }
        }
        if includeArtwork, let artwork: CFData = readProperty(kAudioFilePropertyAlbumArtwork, from: file),
           (1...AudioArtwork.maximumSize).contains(CFDataGetLength(artwork)) {
            let bytes = artwork as Data
            let mime: String
            if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { mime = "image/jpeg" }
            else if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { mime = "image/png" }
            else { return metadata }
            metadata.artwork = AudioArtwork(data: bytes, mime: mime)
        }
        // Core Audio не показывает номер диска, исполнителя альбома и свободные теги.
        if let values = try? readItems(url) {
            let explicit = readFields(values, includeArtwork: includeArtwork)
            metadata.fields.merge(explicit.fields) { _, value in value }
            if let artwork = explicit.artwork { metadata.artwork = artwork }
            metadata.replayGain = explicit.replayGain
        }
        return metadata
    }

    private static func readProperty<Value: AnyObject>(_ property: AudioFilePropertyID, from file: AudioFileID) -> Value? {
        var retained: Unmanaged<Value>?
        var size = UInt32(MemoryLayout.size(ofValue: retained))
        let status = withUnsafeMutablePointer(to: &retained) { pointer in
            AudioFileGetProperty(file, property, &size, UnsafeMutableRawPointer(pointer))
        }
        return status == noErr ? retained?.takeRetainedValue() : nil
    }
}

extension MPEG4Metadata {
    private typealias Failure = AudioMetadataFile.Failure

    private static let fieldCodes: [AudioTagField: UInt32] = [
        .title: code("©nam"), .artist: code("©ART"), .albumArtist: code("aART"),
        .album: code("©alb"), .genre: code("©gen"), .year: code("©day"),
        .track: code("trkn"), .disc: code("disk"), .comment: code("©cmt")
    ]
    private static let coverCode = code("covr")
    private static let freeformCode = code("----")
    private static let iTunesDomain = Data("com.apple.iTunes".utf8)

    private struct Header {
        let type: UInt32
        let size: UInt64
        let length: Int
        let extendsToEnd: Bool

        static func read(_ data: Data, available: UInt64) throws -> Header {
            var reader = TagByteReader(data)
            let shortSize = try reader.integer(4)
            let type = UInt32(try reader.integer(4))
            let length = shortSize == 1 ? 16 : 8
            let size: UInt64
            if shortSize == 1 { size = UInt64(bitPattern: Int64(try reader.integer(8))) }
            else { size = shortSize == 0 ? available : UInt64(shortSize) }
            guard size >= UInt64(length), size <= available else { throw Failure.damaged }
            return Header(type: type, size: size, length: length, extendsToEnd: shortSize == 0)
        }
    }

    private struct Box {
        let type: UInt32
        let payload: Data
        let original: Data?

        init(type: UInt32, payload: Data) {
            self.type = type
            self.payload = payload
            original = nil
        }

        private init(header: Header, bytes: Data) {
            type = header.type
            payload = Data(bytes.dropFirst(header.length))
            // После добавления соседа размер 0 перестал бы обозначать эту коробку.
            original = header.extendsToEnd ? nil : bytes
        }

        var bytes: Data {
            if let original = original { return original }
            var data = Data()
            data.appendTagInteger(payload.count + 8, bytes: 4)
            data.appendTagInteger(Int(type), bytes: 4)
            data.append(payload)
            return data
        }

        static func children(_ bytes: Data) throws -> [Box] {
            var offset = 0
            var result: [Box] = []
            while offset < bytes.count {
                let header = try Header.read(bytes.subdata(in: offset..<min(offset + 16, bytes.count)),
                                             available: UInt64(bytes.count - offset))
                let end = offset + Int(header.size)
                result.append(Box(header: header, bytes: bytes.subdata(in: offset..<end)))
                offset = end
            }
            return result
        }

        static func container(_ type: UInt32, _ children: [Box], prefix: Data = Data()) -> Box {
            var payload = prefix
            for child in children { payload.append(child.bytes) }
            return Box(type: type, payload: payload)
        }
    }

    private struct Movie {
        let offset: UInt64
        let header: Header
        let end: UInt64
        let tailExtendsToEnd: Bool

        static func locate(_ input: FileHandle, forWriting: Bool) throws -> Movie {
            let end = try input.seekToEnd()
            var offset: UInt64 = 0
            var movie: (UInt64, Header)?
            var tailExtendsToEnd = false
            var hasMedia = false
            while offset < end {
                try input.seek(toOffset: offset)
                let bytes = try input.readTagBytes(Int(min(16, end - offset)))
                let header = try Header.read(bytes, available: end - offset)
                switch header.type {
                case code("moov"):
                    guard movie == nil else { throw Failure.unsupportedLayout }
                    movie = (offset, header)
                case code("mdat"): hasMedia = true
                case code("moof"), code("mfra"), code("sidx"):
                    if forWriting { throw Failure.unsupportedLayout }
                default: break
                }
                tailExtendsToEnd = header.extendsToEnd && header.type != code("moov")
                offset += header.size
            }
            guard let (start, header) = movie, hasMedia else { throw Failure.unsupportedLayout }
            guard header.size <= UInt64(AudioMetadataFile.maximumMetadata) else { throw Failure.tooLarge }
            return Movie(offset: start, header: header, end: end, tailExtendsToEnd: tailExtendsToEnd)
        }

        func children(_ input: FileHandle) throws -> [Box] {
            try input.seek(toOffset: offset + UInt64(header.length))
            return try Box.children(input.readTagBytes(Int(header.size) - header.length))
        }
    }

    private static func code(_ name: String) -> UInt32 {
        name.unicodeScalars.reduce(0) { ($0 << 8) | $1.value }
    }

    /// Ищет только метаданные mdir. Контейнеры mdta с индексированными ключами
    /// и прочие схемы сохраняются целиком, поскольку их индексы имеют другой смысл.
    private static func iTunesMeta(in userData: [Box]) throws -> (Int, [Box])? {
        for (index, box) in userData.enumerated() where box.type == code("meta") {
            guard box.payload.count >= 4 else { throw Failure.damaged }
            let contents = try Box.children(Data(box.payload.dropFirst(4)))
            if let handler = contents.first(where: { $0.type == code("hdlr") }) {
                if handler.payload.dropFirst(8).starts(with: "mdir".utf8) { return (index, contents) }
            } else if contents.contains(where: { $0.type == code("ilst") }),
                      !contents.contains(where: { $0.type == code("keys") }) {
                return (index, contents)
            }
        }
        return nil
    }

    private static func readItems(_ url: URL) throws -> [Box] {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let movie = try Movie.locate(input, forWriting: false)
        guard let userData = try movie.children(input).first(where: { $0.type == code("udta") }),
              let (_, metadata) = try iTunesMeta(in: Box.children(userData.payload)),
              let items = metadata.first(where: { $0.type == code("ilst") }) else { return [] }
        return try Box.children(items.payload)
    }

    private static func replayGainTag(_ item: Box, children: [Box]) -> ReplayGainValues.Tag? {
        guard item.type == freeformCode,
              let domain = children.first(where: { $0.type == code("mean") }),
              domain.payload.dropFirst(4) == iTunesDomain,
              let name = children.first(where: { $0.type == code("name") }),
              let key = String(data: name.payload.dropFirst(4), encoding: .utf8) else { return nil }
        return ReplayGainValues.Tag(rawValue: key.uppercased())
    }

    private static func readFields(_ items: [Box], includeArtwork: Bool) -> AudioMetadata {
        var result = AudioMetadata()
        for item in items {
            guard let children = try? Box.children(item.payload),
                  let data = children.first(where: { $0.type == code("data") }),
                  data.payload.count >= 8 else { continue }
            let value = data.payload.dropFirst(8)
            if let tag = replayGainTag(item, children: children),
               let text = String(data: value, encoding: .utf8) {
                result.replayGain.readTag(tag.rawValue, value: text)
            }
            if item.type == coverCode, includeArtwork, result.artwork == nil,
               (1...AudioArtwork.maximumSize).contains(value.count) {
                let mime = data.payload[3] == 13 ? "image/jpeg" : data.payload[3] == 14 ? "image/png" : nil
                if let mime = mime { result.artwork = AudioArtwork(data: Data(value), mime: mime) }
            }
            guard let field = fieldCodes.first(where: { $0.value == item.type })?.key,
                  result.fields[field] == nil else { continue }
            if field == .track || field == .disc {
                var reader = TagByteReader(Data(value))
                guard (try? reader.read(2)) != nil, let number = try? reader.integer(2),
                      let total = try? reader.integer(2), number > 0 else { continue }
                result.fields[field] = total > 0 ? "\(number)/\(total)" : String(number)
            } else {
                switch data.payload[3] {
                case 1: result.fields[field] = String(data: value, encoding: .utf8)
                case 2: result.fields[field] = String(data: value, encoding: .utf16BigEndian)
                default: break
                }
            }
        }
        return result
    }

    static func write(_ edit: AudioTagEdit, source: URL, destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let movie = try Movie.locate(input, forWriting: true)
        guard !movie.tailExtendsToEnd else { throw Failure.unsupportedLayout }
        var children = try movie.children(input)
        guard !children.contains(where: { [code("cmov"), code("mvex")].contains($0.type) }) else {
            throw Failure.unsupportedLayout
        }
        let userIndex = children.firstIndex { $0.type == code("udta") }
        var userData = try userIndex.map { try Box.children(children[$0].payload) } ?? []
        let existing = try iTunesMeta(in: userData)
        var meta = existing?.1 ?? []
        if !meta.contains(where: { $0.type == code("hdlr") }) {
            // FullBox, predefined, handler_type, три зарезервированных слова и пустое имя.
            var handler = Data(count: 8)
            handler.append(contentsOf: "mdirappl".utf8)
            handler.append(Data(count: 9))
            meta.insert(Box(type: code("hdlr"), payload: handler), at: 0)
        }
        let itemIndex = meta.firstIndex { $0.type == code("ilst") }
        let items = try itemIndex.map { try Box.children(meta[$0].payload) } ?? []
        let list = Box.container(code("ilst"), try updatedItems(items, edit: edit))
        if let itemIndex = itemIndex { meta[itemIndex] = list } else { meta.append(list) }
        let prefix = existing.map { Data(userData[$0.0].payload.prefix(4)) } ?? Data(count: 4)
        let metadata = Box.container(code("meta"), meta, prefix: prefix)
        if let (index, _) = existing { userData[index] = metadata } else { userData.append(metadata) }
        let userBox = Box.container(code("udta"), userData)
        if let userIndex = userIndex { children[userIndex] = userBox } else { children.append(userBox) }
        let updatedMovie = Box.container(code("moov"), children).bytes
        guard updatedMovie.count <= AudioMetadataFile.maximumMetadata else { throw Failure.tooLarge }

        try Data().write(to: destination)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.copyTagBytes(from: 0, count: movie.offset, to: output)
        let movieEnd = movie.offset + movie.header.size
        if movieEnd < movie.end {
            // Оставляем объём старого moov как free и переносим новый moov в конец.
            // Позиции mdat и все абсолютные смещения сэмплов stco/co64 сохраняются.
            // Разреженная область также убирает байты удалённых метаданных из старого moov.
            var free = Data()
            free.appendTagInteger(Int(movie.header.size), bytes: 4)
            free.appendTagInteger(Int(code("free")), bytes: 4)
            try output.write(contentsOf: free)
            try output.seek(toOffset: movieEnd)
            try input.copyTagBytes(from: movieEnd, count: movie.end - movieEnd, to: output)
        }
        try output.write(contentsOf: updatedMovie)
        try output.synchronize()
        try output.close()
    }

    private static func updatedItems(_ items: [Box], edit: AudioTagEdit) throws -> [Box] {
        var result = items.filter { item in
            if item.type == coverCode { return !edit.changesArtwork }
            if item.type == code("gnre") { return edit.fields[.genre] == nil }
            if let field = fieldCodes.first(where: { $0.value == item.type })?.key {
                return edit.fields[field] == nil
            }
            if item.type == freeformCode, edit.replayGain != nil, let children = try? Box.children(item.payload) {
                return replayGainTag(item, children: children) == nil
            }
            return true
        }
        for field in AudioTagField.allCases {
            guard let text = edit.fields[field], !text.isEmpty, let type = fieldCodes[field] else { continue }
            let data: Box
            if field == .track || field == .disc {
                let parts = text.split(separator: "/")
                guard let first = parts.first, let number = UInt16(first),
                      let total = parts.count == 2 ? UInt16(parts[1]) : 0 else { throw Failure.invalidField(field) }
                var bytes = Data(count: 2)
                bytes.appendTagInteger(Int(number), bytes: 2)
                bytes.appendTagInteger(Int(total), bytes: 2)
                if field == .track { bytes.append(Data(count: 2)) }
                data = valueBox(0, bytes)
            } else {
                data = valueBox(1, Data(text.utf8))
            }
            result.append(Box.container(type, [data]))
        }
        if case .replace(let artwork) = edit.artwork {
            result.append(Box.container(coverCode, [valueBox(artwork.mime == "image/jpeg" ? 13 : 14, artwork.data)]))
        }
        if let gain = edit.replayGain {
            for tag in ReplayGainValues.Tag.allCases {
                guard let text = gain.tagValue(tag) else { continue }
                var domain = Data(count: 4)
                domain.append(iTunesDomain)
                var name = Data(count: 4)
                name.append(contentsOf: tag.rawValue.lowercased().utf8)
                result.append(Box.container(freeformCode, [
                    Box(type: code("mean"), payload: domain), Box(type: code("name"), payload: name),
                    valueBox(1, Data(text.utf8))
                ]))
            }
        }
        return result
    }

    private static func valueBox(_ type: Int, _ value: Data) -> Box {
        var payload = Data()
        payload.appendTagInteger(type, bytes: 4)
        payload.append(Data(count: 4)) // Код языка.
        payload.append(value)
        return Box(type: code("data"), payload: payload)
    }
}
