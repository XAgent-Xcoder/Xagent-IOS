func check(_ code: String?, _ expected: LoginStorefront, _ providers: [String], canRetry: Bool) {
    let result = LoginStorefront(code: code)
    precondition(result == expected, "Wrong group for \(String(describing: code))")
    precondition(result.providers == providers, "Wrong providers or order for \(String(describing: code))")
    precondition(result.canRetry == canRetry, "Wrong retry policy for \(String(describing: code))")
}

check("CHN", .mainland, ["wechat", "apple"], canRetry: false)
for code in ["HKG", "USA", "JPN", "MAC", "TWN", "GBR", "XKX"] {
    check(code, .international, ["google", "apple", "x"], canRetry: false)
}
for code in [nil, "", "   ", "ZZZ", "AAA", "CN", "US", "CHNN", "chn", "usa", " USA", "CHN\n", "156", "US1"] {
    check(code, .unknown, ["apple"], canRetry: true)
}

// Check the API without querying the host's real storefront.
let _: () async -> [String: String] = LoginStorefront.current
let first = LoginStorefront.snapshot(code: "HKG")
let next = LoginStorefront.snapshot(code: "USA")
precondition(Set(first.keys) == ["group", "marker"])
precondition(first["group"] == "international" && next["group"] == first["group"])
precondition(first == LoginStorefront.snapshot(code: "HKG"))
precondition(first["marker"]?.isEmpty == false && next["marker"]?.isEmpty == false)
precondition(first["marker"] != "HKG" && next["marker"] != "USA")
precondition(first["marker"] != next["marker"])
precondition(LoginStorefront.snapshot(code: nil)["group"] == "unknown")
print("Storefront login checks passed")
