import Foundation

/// P1a (D-0110): reads a typed coordinate or a pasted map link into one latitude and longitude, offline. Nothing is ever fetched,
/// resolved or handed to another app: a short link, an address or a place name is refused as needing a lookup.
///
/// The rules follow the P1 research (50 fixtures, copied into `CoordinateInputTests`) and the PM's two defaults:
/// - a bare pair is latitude first; it is swapped only when the first number can't be a latitude, or (on a map) when the
///   latitude-first reading is off the map and the swapped one is on it. Either swap is shown as "read as longitude, latitude";
/// - a link with only a view centre is accepted and shown as "Map centre"; an explicit pin always wins over a centre.
public enum CoordinateInput {
    /// How the point was read, for the preview line.
    public enum Reading: String, Sendable, Equatable {
        /// Typed coordinates, read as given (latitude first, or as the hemisphere letters say).
        case typed
        /// An explicit point in a link (a pin, a marker, a query of coordinates).
        case pin
        /// Only the view centre of a link.
        case mapCentre
        /// A bare pair read as longitude, latitude.
        case swapped

        /// The preview's words, or nil when there is nothing to add to the numbers.
        public var note: String? {
            switch self {
            case .typed: return nil
            case .pin: return "Pin"
            case .mapCentre: return "Map centre"
            case .swapped: return "Read as longitude, latitude"
            }
        }
    }

    public struct Point: Sendable, Equatable {
        public let lat: Double
        public let lon: Double
        public let reading: Reading

        public init(lat: Double, lon: Double, reading: Reading) {
            self.lat = lat
            self.lon = lon
            self.reading = reading
        }
    }

    /// Why an input is refused. The messages are the research's, plus one for maps with no real position.
    public enum Refusal: String, Error, Sendable, Equatable, CaseIterable {
        case lookup, range, format, ambiguous, unsupported, outsideMap, noPosition

        public var message: String {
            switch self {
            case .lookup:
                return "This link needs an online lookup. Paste coordinates or a full map link that includes coordinates."
            case .range: return "Latitude must be between −90 and 90, and longitude between −180 and 180."
            case .format: return "Enter coordinates as latitude, longitude, or paste a map link that includes coordinates."
            case .ambiguous: return "This input contains conflicting coordinates. Enter one location."
            case .unsupported: return "This map-link format isn’t supported. Paste latitude and longitude."
            case .outsideMap: return "This location is outside the selected map."
            case .noPosition: return "This map has no real position. Click the map to add a landmark."
            }
        }
    }

    /// Reads the text with no map: the point, or why it is refused (never `.outsideMap` or `.noPosition`).
    public static func parse(_ text: String) -> Result<Point, Refusal> {
        parseDetailed(text).map(\.point)
    }

    /// Reads the text for a map: refused on a map with no real position, swapped by the map rule, and refused when off the map.
    public static func read(_ text: String, on map: LandmarkMap) -> Result<Point, Refusal> {
        guard map.hasRealPosition else { return .failure(.noPosition) }
        switch parseDetailed(text) {
        case .failure(let refusal):
            return .failure(refusal)
        case .success(let parsed):
            if map.contains(lat: parsed.point.lat, lon: parsed.point.lon) { return .success(parsed.point) }
            if let alt = parsed.alternate, map.contains(lat: alt.lat, lon: alt.lon) {
                return .success(Point(lat: alt.lat, lon: alt.lon, reading: .swapped))
            }
            return .failure(.outsideMap)
        }
    }

    // MARK: - Internals

    struct Parsed {
        let point: Point
        /// For a bare pair whose both orders are legal: the longitude-first reading, for the map rule.
        let alternate: (lat: Double, lon: Double)?
    }

    static func parseDetailed(_ raw: String) -> Result<Parsed, Refusal> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.format) }
        if let url = linkText(text) {
            return LinkParser.parse(url).map { Parsed(point: $0, alternate: nil) }
        }
        return TextParser.parse(text)
    }

    /// The text as a link when it is one: a scheme ("https://", "geo:"), or a bare host and path with no spaces (given "https://").
    static func linkText(_ text: String) -> String? {
        let lower = text.lowercased()
        if lower.hasPrefix("geo:") { return text }
        if let r = lower.range(of: "://"), lower[lower.startIndex..<r.lowerBound].allSatisfy({ $0.isLetter || $0 == "+" || $0 == "-" || $0 == "." }),
           r.lowerBound != lower.startIndex {
            return text
        }
        // "maps.apple.com/?ll=…" typed without a scheme.
        if !lower.contains(where: \.isWhitespace),
           lower.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}([/?#]|$)"#, options: .regularExpression) != nil {
            return "https://" + text
        }
        return nil
    }

    /// The range test: latitude within ±90, longitude within ±180, both inclusive, both finite.
    static func inRange(lat: Double, lon: Double) -> Bool {
        lat.isFinite && lon.isFinite && abs(lat) <= 90 && abs(lon) <= 180
    }

    /// A strict decimal: an optional sign, digits with an optional fraction (a period), nothing else. No exponent, no "nan".
    static func decimal(_ s: Substring) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{2212}", with: "-")
        guard t.range(of: #"^[+-]?(\d+(\.\d+)?|\.\d+)$"#, options: .regularExpression) != nil else { return nil }
        return Double(t)
    }
}

// MARK: - Coordinate text

enum TextParser {
    private enum Token: Equatable {
        case number(String)
        case mark(Int)        // 0 degrees, 1 minutes, 2 seconds
        case hemi(Character)  // N, S, E, W
    }

    private struct Component {
        var value: Double
        /// 0 latitude, 1 longitude, nil not given.
        var axis: Int?
    }

    private enum Failure: Error { case refuse(CoordinateInput.Refusal) }

    static func parse(_ text: String) -> Result<CoordinateInput.Parsed, CoordinateInput.Refusal> {
        do {
            let normalised = normalise(text)
            let parts = normalised.split(separator: ",", omittingEmptySubsequences: false)
            var components: [Component]
            switch parts.count {
            case 1:
                components = try splitWithoutComma(tokenise(String(parts[0])))
            case 2:
                components = [try component(tokenise(String(parts[0]))), try component(tokenise(String(parts[1])))]
            default:
                // More than one comma: decimal commas ("40,7527, -73,9772") or a list. Ask for decimal points.
                return .failure(.format)
            }
            guard components.count == 2 else { return .failure(.format) }
            return assemble(components[0], components[1])
        } catch Failure.refuse(let refusal) {
            return .failure(refusal)
        } catch {
            return .failure(.format)
        }
    }

    private static func normalise(_ text: String) -> String {
        var out = ""
        for ch in text {
            switch ch {
            case "\u{2212}", "\u{FE63}", "\u{FF0D}": out.append("-")
            case "\u{2032}", "\u{2019}", "\u{2018}", "\u{02B9}", "\u{00B4}": out.append("'")
            case "\u{2033}", "\u{201D}", "\u{201C}", "\u{02BA}": out.append("\"")
            case "\u{00BA}", "\u{02DA}": out.append("°")
            default: out.append(ch.isASCII ? Character(ch.uppercased()) : ch)
            }
        }
        return out
    }

    private static func tokenise(_ s: String) throws -> [Token] {
        var tokens: [Token] = []
        var number = ""
        func flush() { if !number.isEmpty { tokens.append(.number(number)); number = "" } }
        for ch in s {
            if ch.isWhitespace { flush(); continue }
            if ch.isASCII, ch.isNumber || ch == "." { number.append(ch); continue }
            if ch == "-" || ch == "+" {
                // A sign starts a number; one glued to a number before it ("40.7527-73.9772") is junk.
                if !number.isEmpty { throw Failure.refuse(.format) }
                number.append(ch); continue
            }
            flush()
            switch ch {
            case "°": tokens.append(.mark(0))
            case "'": tokens.append(.mark(1))
            case "\"": tokens.append(.mark(2))
            case "N", "S", "E", "W": tokens.append(.hemi(ch))
            default: throw Failure.refuse(.format)
            }
        }
        flush()
        return tokens
    }

    /// No comma: a component ends at a hemisphere letter that follows its numbers; with no letters at all, only two plain
    /// numbers ("40.7527 -73.9772") make a pair.
    private static func splitWithoutComma(_ tokens: [Token]) throws -> [Component] {
        let hasHemi = tokens.contains { if case .hemi = $0 { return true } else { return false } }
        if !hasHemi {
            guard tokens.count == 2, case .number = tokens[0], case .number = tokens[1] else { throw Failure.refuse(.format) }
            return [try component([tokens[0]]), try component([tokens[1]])]
        }
        var groups: [[Token]] = []
        var current: [Token] = []
        if case .hemi = tokens[0] {
            // Letters in front ("N 40.75 W 73.98"): each letter starts a coordinate.
            for token in tokens {
                if case .hemi = token, !current.isEmpty { groups.append(current); current = [] }
                current.append(token)
            }
            groups.append(current)
            return try groups.map(component)
        }
        for token in tokens {
            if case .hemi = token {
                let hasNumber = current.contains { if case .number = $0 { return true } else { return false } }
                current.append(token)
                if hasNumber { groups.append(current); current = [] }
            } else {
                current.append(token)
            }
        }
        if !current.isEmpty { groups.append(current) }
        return try groups.map(component)
    }

    /// One coordinate: [letter] [sign]degrees[°] [minutes['] [seconds["]]] [letter].
    private static func component(_ tokens: [Token]) throws -> Component {
        var hemi: Character?
        var numbers: [(text: String, mark: Int?)] = []
        for (i, token) in tokens.enumerated() {
            switch token {
            case .hemi(let h):
                // A letter only at either end, and only one.
                guard hemi == nil, i == 0 || i == tokens.count - 1 else { throw Failure.refuse(.format) }
                hemi = h
            case .number(let n):
                numbers.append((n, nil))
            case .mark(let m):
                guard let last = numbers.last, last.mark == nil, numbers.count - 1 == m,
                      i > 0, case .number = tokens[i - 1] else { throw Failure.refuse(.format) }
                numbers[numbers.count - 1].mark = m
            }
        }
        guard (1...3).contains(numbers.count) else { throw Failure.refuse(.format) }
        var sign: Double = 1
        var explicitSign: Character?
        var values: [Double] = []
        for (k, n) in numbers.enumerated() {
            var text = Substring(n.text)
            if let first = text.first, first == "-" || first == "+" {
                guard k == 0 else { throw Failure.refuse(.format) }
                explicitSign = first
                if first == "-" { sign = -1 }
                text = text.dropFirst()
            }
            guard text.range(of: #"^(\d+(\.\d+)?|\.\d+)$"#, options: .regularExpression) != nil, let v = Double(text), v.isFinite
            else { throw Failure.refuse(.format) }
            // Every part but the last is whole.
            if k < numbers.count - 1, text.contains(".") { throw Failure.refuse(.format) }
            if k > 0, v >= 60 { throw Failure.refuse(.format) }
            values.append(v)
        }
        var magnitude = values[0]
        if values.count > 1 { magnitude += values[1] / 60 }
        if values.count > 2 { magnitude += values[2] / 3600 }
        var axis: Int?
        if let hemi {
            axis = (hemi == "N" || hemi == "S") ? 0 : 1
            let negative = hemi == "S" || hemi == "W"
            if let explicitSign {
                // A sign that disagrees with the letter, or a plus with S or W, is a conflict.
                if (explicitSign == "-") != negative { throw Failure.refuse(.ambiguous) }
            }
            sign = negative ? -1 : 1
        }
        return Component(value: sign * magnitude, axis: axis)
    }

    private static func assemble(_ a: Component, _ b: Component) -> Result<CoordinateInput.Parsed, CoordinateInput.Refusal> {
        let lat: Double, lon: Double
        switch (a.axis, b.axis) {
        case let (x?, y?):
            guard x != y else { return .failure(.format) }
            (lat, lon) = x == 0 ? (a.value, b.value) : (b.value, a.value)
        case let (x?, nil):
            (lat, lon) = x == 0 ? (a.value, b.value) : (b.value, a.value)
        case let (nil, y?):
            (lat, lon) = y == 1 ? (a.value, b.value) : (b.value, a.value)
        case (nil, nil):
            let forward = CoordinateInput.inRange(lat: a.value, lon: b.value)
            let reversed = CoordinateInput.inRange(lat: b.value, lon: a.value)
            if forward {
                let alternate = reversed && (a.value != b.value) ? (lat: b.value, lon: a.value) : nil
                return .success(.init(point: .init(lat: a.value, lon: b.value, reading: .typed), alternate: alternate))
            }
            if reversed {
                return .success(.init(point: .init(lat: b.value, lon: a.value, reading: .swapped), alternate: nil))
            }
            return .failure(.range)
        }
        guard CoordinateInput.inRange(lat: lat, lon: lon) else { return .failure(.range) }
        return .success(.init(point: .init(lat: lat, lon: lon, reading: .typed), alternate: nil))
    }
}

// MARK: - Map links

enum LinkParser {
    typealias Pair = (lat: Double, lon: Double)

    /// What one link offers: explicit points, view centres, and whether it names something only a lookup could find.
    struct Findings {
        var pins: [Pair] = []
        var centres: [Pair] = []
        var needsLookup = false
    }

    private enum Failure: Error { case refuse(CoordinateInput.Refusal) }

    static func parse(_ text: String) -> Result<CoordinateInput.Point, CoordinateInput.Refusal> {
        do {
            let findings: Findings
            if text.lowercased().hasPrefix("geo:") {
                findings = try geo(String(text.dropFirst(4)))
            } else {
                findings = try web(text)
            }
            if let pin = try single(findings.pins) { return .success(.init(lat: pin.lat, lon: pin.lon, reading: .pin)) }
            if let centre = try single(findings.centres) {
                return .success(.init(lat: centre.lat, lon: centre.lon, reading: .mapCentre))
            }
            return .failure(findings.needsLookup ? .lookup : .unsupported)
        } catch Failure.refuse(let refusal) {
            return .failure(refusal)
        } catch {
            return .failure(.format)
        }
    }

    /// One point from several at the same priority: identical ones are one, different ones are a conflict.
    private static func single(_ pairs: [Pair]) throws -> Pair? {
        guard let first = pairs.first else { return nil }
        for p in pairs.dropFirst() where abs(p.lat - first.lat) > 1e-9 || abs(p.lon - first.lon) > 1e-9 {
            throw Failure.refuse(.ambiguous)
        }
        return first
    }

    // MARK: Pieces of a link

    private struct WebLink {
        var host: String
        var path: String
        /// Raw (still encoded) name and value pairs, in order.
        var query: [(name: String, value: String)]
        var fragment: String
    }

    private static func split(_ text: String) throws -> WebLink {
        guard let schemeEnd = text.range(of: "://") else { throw Failure.refuse(.unsupported) }
        let scheme = text[..<schemeEnd.lowerBound].lowercased()
        guard scheme == "https" || scheme == "http" else { throw Failure.refuse(.unsupported) }
        var rest = Substring(text[schemeEnd.upperBound...])
        var fragment = ""
        if let hash = rest.firstIndex(of: "#") { fragment = String(rest[rest.index(after: hash)...]); rest = rest[..<hash] }
        var queryText = ""
        if let q = rest.firstIndex(of: "?") { queryText = String(rest[rest.index(after: q)...]); rest = rest[..<q] }
        let hostEnd = rest.firstIndex(of: "/") ?? rest.endIndex
        var host = rest[..<hostEnd].lowercased()
        let path = String(rest[hostEnd...])
        // A user part ("maps.apple.com@elsewhere") or a port is not a recognised link.
        guard !host.contains("@"), !host.contains(":"), !host.isEmpty else { throw Failure.refuse(.unsupported) }
        if host.hasSuffix(".") { host.removeLast() }
        let query = queryText.split(separator: "&").map { item -> (String, String) in
            if let eq = item.firstIndex(of: "=") { return (String(item[..<eq]), String(item[item.index(after: eq)...])) }
            return (String(item), "")
        }
        return WebLink(host: host, path: path, query: query, fragment: fragment)
    }

    /// Decodes percent escapes once ("+" is a space in a query value). An escape that isn't valid is a format error.
    private static func decode(_ s: String, plusIsSpace: Bool = true) throws -> String {
        let spaced = plusIsSpace ? s.replacingOccurrences(of: "+", with: " ") : s
        guard let out = spaced.removingPercentEncoding else { throw Failure.refuse(.format) }
        return out
    }

    /// The decoded values of a query field, by name (case ignored).
    private static func values(_ link: WebLink, _ name: String) throws -> [String] {
        try link.query.filter { (try? decode($0.name).lowercased()) == name }.map { try decode($0.value) }
    }

    /// A strict "lat<sep>lon" pair of decimals, range-checked (links are never swapped).
    private static func pair(_ s: String, separator: Character = ",") throws -> Pair {
        let parts = s.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 2, let lat = CoordinateInput.decimal(parts[0]), let lon = CoordinateInput.decimal(parts[1])
        else { throw Failure.refuse(.format) }
        guard CoordinateInput.inRange(lat: lat, lon: lon) else { throw Failure.refuse(.range) }
        return (lat, lon)
    }

    /// A query value that is meant to be a place: coordinates give a point; words (an address, a name) need a lookup; anything
    /// else that looks like numbers but doesn't read (a value still encoded after one decode, say) is a format error.
    private enum Query { case point(Pair), words }
    private static func query(_ value: String) throws -> Query {
        let t = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{2212}", with: "-")
        if t.isEmpty { return .words }
        // Still encoded after one decode ("40.7527%2C-73.9772"): malformed, not a search. A plain "%" ("50% off") is words.
        if t.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil,
           t.allSatisfy({ $0.isASCII && ($0.isNumber || ".,+-% ABCDEFabcdef".contains($0)) }) {
            throw Failure.refuse(.format)
        }
        // Coordinates need a comma; a lone number ("10001", a postcode or a house number) is a search.
        let numeric = t.contains(",") && t.allSatisfy { $0.isASCII && ($0.isNumber || ".,+- ".contains($0)) }
        if numeric { return .point(try pair(t)) }
        return .words
    }

    // MARK: Web map links

    private static func web(_ text: String) throws -> Findings {
        let link = try split(text)
        switch link.host {
        case "maps.apple.com": return try apple(link)
        case "maps.apple", "maps.app.goo.gl", "goo.gl", "g.co", "bit.ly":
            // Short links: an opaque code that only the provider's redirect can turn into a place.
            var f = Findings(); f.needsLookup = true; return f
        case "google.com", "www.google.com", "maps.google.com": return try google(link)
        case "openstreetmap.org", "www.openstreetmap.org": return try openStreetMap(link)
        case "bing.com", "www.bing.com": return try bing(link)
        default: throw Failure.refuse(.unsupported)
        }
    }

    private static func apple(_ link: WebLink) throws -> Findings {
        var path = link.path.lowercased()
        while path.hasSuffix("/") { path.removeLast() }
        guard ["", "/place", "/frame", "/search"].contains(path) else { throw Failure.refuse(.unsupported) }
        let search = path == "/search"
        var f = Findings()
        for v in try values(link, "coordinate") { f.pins.append(try pair(v)) }
        for name in ["q", "query"] {
            for v in try values(link, name) {
                switch try query(v) {
                case .point(let p): f.pins.append(p)
                case .words: f.needsLookup = true
                }
            }
        }
        for v in try values(link, "ll") { f.centres.append(try pair(v)) }
        // On a search, `center` only biases the search: it is not the place.
        if !search { for v in try values(link, "center") { f.centres.append(try pair(v)) } }
        for name in ["address", "name", "daddr", "place-id", "auid"] {
            if try !values(link, name).isEmpty { f.needsLookup = true }
        }
        return f
    }

    private static func google(_ link: WebLink) throws -> Findings {
        let path = link.path
        let segments = path.split(separator: "/").map(String.init)
        guard segments.first?.lowercased() == "maps" || (link.host == "maps.google.com" && segments.isEmpty)
        else { throw Failure.refuse(.unsupported) }
        // Directions: the numbers are route steps, never one place.
        if segments.contains(where: { $0.lowercased() == "dir" }) { throw Failure.refuse(.unsupported) }
        var f = Findings()
        // Words searched for (after /search/, or in query or q): the view is only where the search was made, not a place.
        var searchedWords = false
        for (i, raw) in segments.enumerated() {
            let segment = try decode(raw, plusIsSpace: false)
            if segment.hasPrefix("data=") {
                // `!3d<lat>!4d<lon>`: the place's own point, as one adjacent pair. A lone !3d or !4d is malformed.
                let body = segment.dropFirst(5)
                let regex = #/!3d([+-]?[0-9.]+)!4d([+-]?[0-9.]+)/#
                let matches = body.matches(of: regex)
                let threes = body.components(separatedBy: "!3d").count - 1
                let fours = body.components(separatedBy: "!4d").count - 1
                guard matches.count == threes, matches.count == fours else { throw Failure.refuse(.format) }
                for m in matches {
                    guard let lat = CoordinateInput.decimal(m.output.1), let lon = CoordinateInput.decimal(m.output.2)
                    else { throw Failure.refuse(.format) }
                    guard CoordinateInput.inRange(lat: lat, lon: lon) else { throw Failure.refuse(.range) }
                    f.pins.append((lat, lon))
                }
            } else if segment.hasPrefix("@") {
                // `@lat,lon,zoom`: the view. A bare "@" (the api=1 form) carries nothing.
                let fields = segment.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
                if fields.count == 1 && fields[0].isEmpty { continue }
                guard fields.count >= 2 else { throw Failure.refuse(.format) }
                f.centres.append(try pair("\(fields[0]),\(fields[1])"))
            } else if i > 0, ["place", "search"].contains(segments[i - 1].lowercased()) {
                // The words after /place/ or /search/: a name, or (rarely) coordinates.
                switch try query(segment.replacingOccurrences(of: "+", with: " ")) {
                case .point(let p): f.pins.append(p)
                case .words:
                    f.needsLookup = true
                    if segments[i - 1].lowercased() == "search" { searchedWords = true }
                }
            }
        }
        for name in ["query", "q"] {
            for v in try values(link, name) {
                switch try query(v) {
                case .point(let p): f.pins.append(p)
                case .words: f.needsLookup = true; searchedWords = true
                }
            }
        }
        for name in ["center", "ll"] { for v in try values(link, name) { f.centres.append(try pair(v)) } }
        if searchedWords { f.centres = [] }
        for name in ["query_place_id", "cid", "ftid", "place_id", "destination", "origin"] {
            if try !values(link, name).isEmpty { f.needsLookup = true }
        }
        return f
    }

    private static func openStreetMap(_ link: WebLink) throws -> Findings {
        var f = Findings()
        let mlat = try values(link, "mlat"), mlon = try values(link, "mlon")
        if !mlat.isEmpty || !mlon.isEmpty {
            // A marker needs both halves; half a marker is malformed, and never falls back to the view.
            guard mlat.count == mlon.count else { throw Failure.refuse(.format) }
            for (la, lo) in zip(mlat, mlon) { f.pins.append(try pair("\(la),\(lo)")) }
        }
        let lat = try values(link, "lat"), lon = try values(link, "lon")
        if !lat.isEmpty || !lon.isEmpty {
            guard lat.count == 1, lon.count == 1 else { throw Failure.refuse(.format) }
            f.centres.append(try pair("\(lat[0]),\(lon[0])"))
        }
        for item in link.fragment.split(separator: "&") where item.hasPrefix("map=") {
            let fields = try decode(String(item.dropFirst(4)), plusIsSpace: false).split(separator: "/", omittingEmptySubsequences: false)
            guard fields.count == 3, CoordinateInput.decimal(fields[0]) != nil else { throw Failure.refuse(.format) }
            f.centres.append(try pair("\(fields[1]),\(fields[2])"))
        }
        let path = link.path.lowercased()
        let searched = try !values(link, "query").isEmpty
        if searched || path.hasPrefix("/search")
            || ["/node/", "/way/", "/relation/"].contains(where: path.hasPrefix) {
            f.needsLookup = true
        }
        return f
    }

    private static func bing(_ link: WebLink) throws -> Findings {
        guard link.path.split(separator: "/").first?.lowercased() == "maps" else { throw Failure.refuse(.unsupported) }
        var f = Findings()
        for v in try values(link, "sp") {
            // `point.<lat>_<lon>_<name>`, several separated by "~".
            for item in v.split(separator: "~") where item.hasPrefix("point.") {
                let fields = item.dropFirst(6).split(separator: "_", omittingEmptySubsequences: false)
                guard fields.count >= 2 else { throw Failure.refuse(.format) }
                f.pins.append(try pair("\(fields[0]),\(fields[1])"))
            }
        }
        for v in try values(link, "cp") { f.centres.append(try pair(v, separator: "~")) }
        for v in try values(link, "q") {
            switch try query(v) {
            case .point(let p): f.pins.append(p)
            case .words: f.needsLookup = true
            }
        }
        for name in ["where1", "where", "ss"] {
            if try !values(link, name).isEmpty { f.needsLookup = true }
        }
        return f
    }

    // MARK: geo: (RFC 5870, with Android's `0,0?q=`)

    private static func geo(_ body: String) throws -> Findings {
        var f = Findings()
        var rest = Substring(body)
        var queryText = ""
        if let q = rest.firstIndex(of: "?") { queryText = String(rest[rest.index(after: q)...]); rest = rest[..<q] }
        let params = rest.split(separator: ";", omittingEmptySubsequences: false)
        guard let coords = params.first else { throw Failure.refuse(.format) }
        let numbers = coords.split(separator: ",", omittingEmptySubsequences: false)
        guard numbers.count == 2 || numbers.count == 3 else { throw Failure.refuse(.format) }
        guard let lat = CoordinateInput.decimal(numbers[0]), let lon = CoordinateInput.decimal(numbers[1]) else {
            throw Failure.refuse(.format)
        }
        if numbers.count == 3, CoordinateInput.decimal(numbers[2]) == nil { throw Failure.refuse(.format) }
        for param in params.dropFirst() {
            let kv = param.split(separator: "=", maxSplits: 1).map { $0.lowercased() }
            guard kv.count == 2 else { throw Failure.refuse(.format) }
            switch kv[0] {
            case "crs": guard kv[1] == "wgs84" else { throw Failure.refuse(.unsupported) }
            case "u": guard let u = CoordinateInput.decimal(Substring(kv[1])), u >= 0 else { throw Failure.refuse(.format) }
            default: break
            }
        }
        guard CoordinateInput.inRange(lat: lat, lon: lon) else { throw Failure.refuse(.range) }
        if lat == 0 && lon == 0 && !queryText.isEmpty {
            // Android: `geo:0,0?q=…` puts the place in q; the 0,0 is only a placeholder.
            for item in queryText.split(separator: "&") where item.lowercased().hasPrefix("q=") {
                var value = try decode(String(item.dropFirst(2)))
                // "lat,lon(Label)": the label in brackets is a name only.
                if let open = value.firstIndex(of: "("), value.hasSuffix(")") { value = String(value[..<open]) }
                switch try query(value) {
                case .point(let p): f.pins.append(p)
                case .words: f.needsLookup = true
                }
            }
            if !f.pins.isEmpty || f.needsLookup { return f }
            // A query with no q: the 0,0 is a placeholder with nothing behind it.
            throw Failure.refuse(.format)
        }
        f.pins.append((lat, lon))
        return f
    }
}
