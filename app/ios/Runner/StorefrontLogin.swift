import StoreKit

/// Determines which login options to display, not proof of identity or location.
enum LoginStorefront: String {
    case mainland, international, unknown

    init(code: String?) {
        guard let code = code, code.utf8.count == 3, Self.knownCodes.contains(code) else {
            self = .unknown
            return
        }
        self = code == "CHN" ? .mainland : .international
    }

    var providers: [String] {
        switch self {
        case .mainland: return ["wechat", "apple"]
        case .international: return ["google", "apple", "x"]
        case .unknown: return ["apple"]
        }
    }

    var canRetry: Bool { self == .unknown }

    static func current() async -> [String: String] {
        snapshot(code: await StoreKit.Storefront.current?.countryCode)
    }

    static func snapshot(code: String?) -> [String: String] {
        // Swift seeds Hasher per process. Only compare within a login; this is
        // neither a persistent identifier nor a security credential.
        var hasher = Hasher()
        hasher.combine(code)
        return ["group": LoginStorefront(code: code).rawValue, "marker": String(hasher.finalize())]
    }

    // ISO 3166-1 alpha-3 plus Apple's XKX. Unassigned codes must not enable providers.
    private static let knownCodes = Set("""
        ABW AFG AGO AIA ALA ALB AND ARE ARG ARM ASM ATA ATF ATG AUS AUT AZE BDI
        BEL BEN BES BFA BGD BGR BHR BHS BIH BLM BLR BLZ BMU BOL BRA BRB BRN BTN
        BVT BWA CAF CAN CCK CHE CHL CHN CIV CMR COD COG COK COL COM CPV CRI CUB
        CUW CXR CYM CYP CZE DEU DJI DMA DNK DOM DZA ECU EGY ERI ESH ESP EST ETH
        FIN FJI FLK FRA FRO FSM GAB GBR GEO GGY GHA GIB GIN GLP GMB GNB GNQ GRC
        GRD GRL GTM GUF GUM GUY HKG HMD HND HRV HTI HUN IDN IMN IND IOT IRL IRN
        IRQ ISL ISR ITA JAM JEY JOR JPN KAZ KEN KGZ KHM KIR KNA KOR KWT LAO LBN
        LBR LBY LCA LIE LKA LSO LTU LUX LVA MAC MAF MAR MCO MDA MDG MDV MEX MHL
        MKD MLI MLT MMR MNE MNG MNP MOZ MRT MSR MTQ MUS MWI MYS MYT NAM NCL NER
        NFK NGA NIC NIU NLD NOR NPL NRU NZL OMN PAK PAN PCN PER PHL PLW PNG POL
        PRI PRK PRT PRY PSE PYF QAT REU ROU RUS RWA SAU SDN SEN SGP SGS SHN SJM
        SLB SLE SLV SMR SOM SPM SRB SSD STP SUR SVK SVN SWE SWZ SXM SYC SYR TCA
        TCD TGO THA TJK TKL TKM TLS TON TTO TUN TUR TUV TWN TZA UGA UKR UMI URY
        USA UZB VAT VCT VEN VGB VIR VNM VUT WLF WSM XKX YEM ZAF ZMB ZWE
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))
}
