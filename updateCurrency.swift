import Foundation

let source = URL(string: "https://www.floatrates.com/daily/usd.json")!
let destination = URL(fileURLWithPath: "./ConnectUI/Model/currency.json")

// FloatRates supplies either JSON numbers or decimal strings.
func normalizedRates(_ data: Data) throws -> Data {
    guard var rates = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
          ["eur", "cny", "gbp", "jpy"].allSatisfy({ rates[$0] != nil }) else {
        throw URLError(.cannotParseResponse)
    }
    for (key, var row) in rates {
        guard row["code"] as? String == key.uppercased(),
              let date = row["date"] as? String, !date.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        for field in ["rate", "inverseRate"] {
            guard let raw = row[field], let value = Double(String(describing: raw)),
                  value.isFinite, value > 0 else {
                throw URLError(.cannotParseResponse)
            }
            row[field] = value
        }
        rates[key] = row
    }
    return try JSONSerialization.data(withJSONObject: rates, options: [.sortedKeys, .prettyPrinted])
}

do {
    let (data, response) = try await URLSession.shared.data(from: source)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    try normalizedRates(data).write(to: destination, options: .atomic)
    print("Updated \(destination.path)")
} catch {
    print("Currency update failed: \(error)")
    exit(1)
}
