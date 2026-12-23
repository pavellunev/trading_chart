import Foundation
import Testing
import TradingChartCore

// The DailyMentions sample of the Extending article. The article is not compiled, so keep the two copies the same.

/// Daily mention counts of one asset, in a pane under daily candles.
struct DailyMentions: ChartIndicator {
    var asset: String
    /// Midnight UTC of a day to the number of mentions. A day that is not here gets no bar.
    var counts: [Date: Double]

    var id: String { "mentions(\(asset))" }
    var displayName: String { "Mentions \(asset)" }
    var shortName: String { "MENT" }
    var placement: IndicatorPlacement { .pane }

    func calculate(_ input: IndicatorInput) -> IndicatorOutput {
        // A daily count belongs to a daily bar. Other intervals draw nothing.
        guard input.interval.seconds == 86_400 else { return .empty }
        let bars = input.candles.compactMap { candle -> HistogramBar? in
            let midnight = (candle.time.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400
            guard let count = counts[Date(timeIntervalSince1970: midnight)] else { return nil }
            return HistogramBar(time: candle.time, value: count)
        }
        return IndicatorOutput(histograms: [IndicatorHistogram(id: "\(id).histogram", name: "Mentions", bars: bars)])
    }
}

/// Why no mention counts came back. `localizedDescription` is a text the app can show.
enum DailyMentionsError: LocalizedError, Equatable {
    case refused(status: Int, days: Int)
    case noMentions

    var errorDescription: String? {
        switch self {
        case .refused(403, let days) where days > 7:
            "AssetFeed refused \(days) days for this key (HTTP 403). Ask for 7 days, and if that also fails, check the key."
        case .refused(let status, _) where status == 401 || status == 403:
            "AssetFeed rejected the API key (HTTP \(status)). Check ASSETFEED_API_KEY."
        case .refused(let status, _) where status == 402 || status == 429:
            "The AssetFeed request limit for this key is used up (HTTP \(status)). Try again later."
        case .refused(let status, _):
            "The AssetFeed request failed (HTTP \(status))."
        case .noMentions:
            "AssetFeed has no mentions of this asset for these days."
        }
    }
}

/// The mentions of one asset in the last `days` days: 3, 7, 14, 30, 90, 180 or 365. `assetClass` is crypto, stock, etf, forex or commodity.
func loadDailyMentions(
    assetClass: String,
    identifier: String,
    apiKey: String,
    days: Int = 7,
    session: URLSession = .shared
) async throws -> [Date: Double] {
    var components = URLComponents(string: "https://api.assetfeed.com/api/v2/get_chart_data")!
    components.queryItems = [
        URLQueryItem(name: "class", value: assetClass),
        URLQueryItem(name: "identifier", value: identifier),
        URLQueryItem(name: "kind", value: "mentions"),
        URLQueryItem(name: "days", value: String(days)),
    ]
    var request = URLRequest(url: components.url!)
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw DailyMentionsError.refused(status: status, days: days) }

    struct Reply: Decodable {
        struct Point: Decodable {
            var date: String
            var value: Double?
        }
        struct Body: Decodable { var series: [Point] }
        var data: Body
    }
    var counts: [Date: Double] = [:]
    for point in try JSONDecoder().decode(Reply.self, from: data).data.series {
        // A null is a day without a number, not a day with zero mentions.
        guard let value = point.value else { continue }
        counts[try Date(point.date, strategy: .iso8601.year().month().day())] = value
    }
    // A pane of zeros looks empty, so say why instead.
    guard counts.values.contains(where: { $0 > 0 }) else { throw DailyMentionsError.noMentions }
    return counts
}

/// Answers every request with a fixed body and remembers the request.
private final class MockAPI: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var request: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.request = request
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Midnight UTC, `daysAgo` days before today.
private func day(_ daysAgo: Int) -> Date {
    let today = (Date().timeIntervalSince1970 / 86_400).rounded(.down)
    return Date(timeIntervalSince1970: (today - Double(daysAgo)) * 86_400)
}

/// A reply with 7 days that ends the day before yesterday. The numbers are invented.
private func reply(_ values: [String]) -> Data {
    let points = values.enumerated().map { index, value in
        let date = day(8 - index).formatted(.iso8601.year().month().day())
        return "{\"date\":\"\(date)\",\"value\":\(value)}"
    }
    return Data("{\"success\":true,\"data\":{\"series\":[\(points.joined(separator: ","))]},\"meta\":null}".utf8)
}

/// One candle for each of the last `count` days, today included.
private func dailyCandles(_ count: Int, interval: ChartInterval = .days(1), hour: Double = 0) -> IndicatorInput {
    let candles = (0..<count).reversed().map { daysAgo in
        Candle(time: day(daysAgo).addingTimeInterval(hour * 3_600), open: 1.0, high: 1.0, low: 1.0, close: 1.0)
    }
    return IndicatorInput(series: ChartSeries(candles: candles, interval: interval))
}

@Suite("Daily mentions example", .serialized)
struct DailyMentionsExampleTests {
    private func load(days: Int = 7) async throws -> [Date: Double] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockAPI.self]
        return try await loadDailyMentions(
            assetClass: "crypto",
            identifier: "bitcoin",
            apiKey: "test-key",
            days: days,
            session: URLSession(configuration: configuration)
        )
    }

    @Test("Asks for 7 days of mentions with the key in the Authorization header")
    func request() async throws {
        MockAPI.status = 200
        MockAPI.body = reply(["10", "20", "30", "40", "50", "60", "70"])
        let counts = try await load()
        #expect(MockAPI.request?.url?.absoluteString
            == "https://api.assetfeed.com/api/v2/get_chart_data?class=crypto&identifier=bitcoin&kind=mentions&days=7")
        #expect(MockAPI.request?.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(counts.count == 7)
        #expect(counts[day(8)] == 10)
        #expect(counts[day(2)] == 70)
    }

    @Test("Seven bars, and none for yesterday, today or the days before the series")
    func bars() async throws {
        MockAPI.status = 200
        MockAPI.body = reply(["10", "20", "30", "40", "50", "60", "70"])
        let indicator = DailyMentions(asset: "bitcoin", counts: try await load())
        let output = indicator.calculate(dailyCandles(30))
        #expect(output.histograms.first?.bars.map(\.value) == [10, 20, 30, 40, 50, 60, 70])
        #expect(output.histograms.first?.bars.first?.time == day(8))
        #expect(output.histograms.first?.bars.last?.time == day(2))
        #expect(indicator.id == "mentions(bitcoin)")
        #expect(indicator.placement == .pane)
    }

    @Test("A candle that opens during the day takes the count of its UTC day")
    func sessionOpen() async throws {
        MockAPI.status = 200
        MockAPI.body = reply(["10", "20", "30", "40", "50", "60", "70"])
        let input = dailyCandles(30, hour: 13.5)
        let bars = DailyMentions(asset: "AAPL", counts: try await load()).calculate(input).histograms[0].bars
        #expect(bars.count == 7)
        #expect(bars.last?.time == day(2).addingTimeInterval(13.5 * 3_600))
    }

    @Test("A null day is left out, not drawn as zero")
    func nullDay() async throws {
        MockAPI.status = 200
        MockAPI.body = reply(["10", "20", "30", "null", "50", "60", "null"])
        let output = DailyMentions(asset: "bitcoin", counts: try await load()).calculate(dailyCandles(30))
        #expect(output.histograms.first?.bars.map(\.value) == [10, 20, 30, 50, 60])
    }

    @Test("Draws nothing on other intervals or without data")
    func empty() {
        let indicator = DailyMentions(asset: "bitcoin", counts: [day(2): 5])
        #expect(indicator.calculate(dailyCandles(30, interval: .hours(1))).isEmpty)
        #expect(DailyMentions(asset: "bitcoin", counts: [:]).calculate(dailyCandles(30)).isEmpty)
    }

    @Test("A rejected key and a used up limit are named", arguments: [
        (401, "rejected the API key"), (403, "rejected the API key"),
        (402, "request limit"), (429, "request limit"), (500, "request failed"),
    ])
    func refused(status: Int, text: String) async {
        MockAPI.status = status
        MockAPI.body = Data()
        let error = await #expect(throws: DailyMentionsError.self) { try await load() }
        #expect(error?.localizedDescription.contains(text) == true)
        #expect(error?.localizedDescription.contains("HTTP \(status)") == true)
    }

    @Test("A longer window can be asked for")
    func longerWindow() async throws {
        MockAPI.status = 200
        MockAPI.body = reply(["10", "20", "30", "40", "50", "60", "70"])
        _ = try await load(days: 30)
        #expect(MockAPI.request?.url?.query?.hasSuffix("days=30") == true)
    }

    @Test("A window that the key does not cover says to ask for 7 days")
    func windowTooLong() async {
        MockAPI.status = 403
        MockAPI.body = Data()
        let error = await #expect(throws: DailyMentionsError.self) { try await load(days: 30) }
        #expect(error?.localizedDescription.contains("Ask for 7 days") == true)
    }

    @Test("A series without any mention is an error, not an empty looking pane", arguments: [
        ["0", "0", "0", "0", "0", "0", "0"], ["null", "null", "null", "null", "null", "null", "null"], [],
    ])
    func noMentions(values: [String]) async {
        MockAPI.status = 200
        MockAPI.body = reply(values)
        await #expect(throws: DailyMentionsError.noMentions) { try await load() }
    }
}
