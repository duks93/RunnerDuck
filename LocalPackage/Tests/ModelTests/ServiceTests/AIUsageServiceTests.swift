import AllocatedUnfairLock
import Foundation
import Testing

@testable import DataSource
@testable import Model

struct AIUsageServiceTests {
    private let claudeCodeCredentialsJSON = """
        { "claudeAiOauth": { "accessToken": "claude-token", "expiresAt": 1790000000000 } }
        """

    private let codexAuthJSON = """
        { "tokens": { "access_token": "codex-token", "account_id": "account" } }
        """

    private let grokAuthJSON = """
        { "https://auth.x.ai::client": { "key": "grok-token", "user_id": "user" } }
        """

    private func date(_ string: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: string))
    }

    private func response(_ statusCode: Int, _ body: String = "{}") -> (Data, URLResponse) {
        let url = URL(string: "https://example.com")!
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!)
    }

    private func fileDataClient(_ files: [String: String]) -> DataClient {
        testDependency(of: DataClient.self) {
            $0.read = { url in
                guard let body = files.first(where: { url.path().hasSuffix($0.key) })?.value else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                return Data(body.utf8)
            }
        }
    }

    @Test
    func fetchUsage_claudeCode_maps_buckets_and_scoped_limits_to_windows() async throws {
        let requests = AllocatedUnfairLock<[URLRequest]>(initialState: [])
        let sut = AIUsageService(.testDependencies(
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { request in
                    requests.withLock { $0.append(request) }
                    return response(200, """
                        {
                          "five_hour": { "utilization": 42.5, "resets_at": "2026-09-25T15:00:00.123456+00:00" },
                          "seven_day": { "utilization": 120, "resets_at": "2026-09-30T00:00:00Z" },
                          "seven_day_opus": null,
                          "seven_day_sonnet": { "utilization": null, "resets_at": null },
                          "limits": [
                            { "kind": "session", "percent": 42.5 },
                            { "kind": "weekly_scoped", "percent": 7, "scope": { "model": { "display_name": "Claude Sonnet 5" } } }
                          ]
                        }
                        """)
                }
            },
            keychainClient: testDependency(of: KeychainClient.self) { [claudeCodeCredentialsJSON] in
                $0.genericPassword = { _ in Data(claudeCodeCredentialsJSON.utf8) }
            }
        ))
        let bundle = await sut.fetchUsage(of: .claudeCode)
        #expect(bundle == AIUsageBundle(
            provider: .claudeCode,
            status: .available([
                AIUsageWindow(kind: .fiveHour, percentage: 42.5, resetDate: try date("2026-09-25T15:00:00Z")),
                AIUsageWindow(kind: .weekly, percentage: 100, resetDate: try date("2026-09-30T00:00:00Z")),
                AIUsageWindow(kind: .weeklyModel("Sonnet"), percentage: 7),
            ]),
            lastUpdatedDate: .distantPast
        ))
        let request = try #require(requests.withLock { $0.first })
        #expect(request.url == URL(string: "https://api.anthropic.com/api/oauth/usage"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer claude-token")
    }

    @Test
    func fetchUsage_claudeCode_falls_back_to_credentials_file_when_keychain_is_unavailable() async {
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([".claude/.credentials.json": claudeCodeCredentialsJSON]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { _ in response(200, #"{ "five_hour": { "utilization": 1 } }"#) }
            }
        ))
        let bundle = await sut.fetchUsage(of: .claudeCode)
        #expect(bundle?.status == .available([AIUsageWindow(kind: .fiveHour, percentage: 1)]))
    }

    @Test
    func fetchUsage_claudeCode_returns_signInRequired_without_request_when_token_expired() async throws {
        let requestCount = AllocatedUnfairLock(initialState: 0)
        let sut = AIUsageService(.testDependencies(
            dateClient: testDependency(of: DateClient.self) {
                $0.now = { Date(timeIntervalSince1970: 1_800_000_000) }
            },
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { _ in
                    requestCount.withLock { $0 += 1 }
                    return response(200)
                }
            },
            keychainClient: testDependency(of: KeychainClient.self) { [claudeCodeCredentialsJSON] in
                $0.genericPassword = { _ in Data(claudeCodeCredentialsJSON.utf8) }
            }
        ))
        let bundle = await sut.fetchUsage(of: .claudeCode)
        #expect(bundle?.status == .signInRequired)
        #expect(requestCount.withLock(\.self) == 0)
    }

    @Test(arguments: AIUsageProvider.allCases)
    func fetchUsage_returns_nil_when_credentials_are_missing(provider: AIUsageProvider) async {
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([:])
        ))
        #expect(await sut.fetchUsage(of: provider) == nil)
    }

    @Test
    func fetchUsage_codex_classifies_windows_by_declared_duration() async throws {
        let requests = AllocatedUnfairLock<[URLRequest]>(initialState: [])
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([".codex/auth.json": codexAuthJSON]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { request in
                    requests.withLock { $0.append(request) }
                    return response(200, """
                        {
                          "rate_limit": {
                            "primary_window": { "used_percent": 12, "reset_at": 1790000000, "limit_window_seconds": 18000 },
                            "secondary_window": { "used_percent": 34, "reset_at": 1790500000, "limit_window_seconds": 604800 },
                            "tertiary_window": null
                          }
                        }
                        """)
                }
            }
        ))
        let bundle = await sut.fetchUsage(of: .codex)
        #expect(bundle?.status == .available([
            AIUsageWindow(kind: .fiveHour, percentage: 12, resetDate: Date(timeIntervalSince1970: 1_790_000_000)),
            AIUsageWindow(kind: .weekly, percentage: 34, resetDate: Date(timeIntervalSince1970: 1_790_500_000)),
        ]))
        let request = try #require(requests.withLock { $0.first })
        #expect(request.url == URL(string: "https://chatgpt.com/backend-api/wham/usage"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer codex-token")
        #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "account")
    }

    @Test
    func fetchUsage_codex_returns_signInRequired_when_unauthorized() async {
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([".codex/auth.json": codexAuthJSON]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { _ in response(401) }
            }
        ))
        #expect(await sut.fetchUsage(of: .codex)?.status == .signInRequired)
    }

    @Test
    func fetchUsage_codex_returns_failed_when_server_errors() async {
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([".codex/auth.json": codexAuthJSON]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { _ in response(500) }
            }
        ))
        #expect(await sut.fetchUsage(of: .codex)?.status == .failed)
    }

    @Test
    func fetchUsage_grok_prefers_weekly_credits() async throws {
        let requests = AllocatedUnfairLock<[URLRequest]>(initialState: [])
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([".grok/auth.json": grokAuthJSON]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { request in
                    requests.withLock { $0.append(request) }
                    return response(200, """
                        {
                          "config": {
                            "creditUsagePercent": 55.5,
                            "currentPeriod": { "type": "USAGE_PERIOD_TYPE_WEEKLY", "end": "2026-09-28T00:00:00Z" }
                          }
                        }
                        """)
                }
            }
        ))
        let bundle = await sut.fetchUsage(of: .grok)
        #expect(bundle?.status == .available([
            AIUsageWindow(kind: .weekly, percentage: 55.5, resetDate: try date("2026-09-28T00:00:00Z")),
        ]))
        let request = try #require(requests.withLock { $0.first })
        #expect(request.url == URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits"))
        #expect(request.value(forHTTPHeaderField: "x-userid") == "user")
    }

    @Test
    func fetchUsage_grok_falls_back_to_monthly_billing_when_weekly_credits_are_unavailable() async throws {
        let sut = AIUsageService(.testDependencies(
            dataClient: fileDataClient([".grok/auth.json": grokAuthJSON]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { request in
                    guard request.url?.query() == nil else {
                        return response(404)
                    }
                    return response(200, """
                        {
                          "config": {
                            "monthlyLimit": { "val": "5000" },
                            "used": { "val": 1250 },
                            "billingPeriodEnd": "2026-10-01T00:00:00Z"
                          }
                        }
                        """)
                }
            }
        ))
        let bundle = await sut.fetchUsage(of: .grok)
        #expect(bundle?.status == .available([
            AIUsageWindow(kind: .monthly, percentage: 25, resetDate: try date("2026-10-01T00:00:00Z")),
        ]))
    }

    @Test
    func refresh_emits_available_bundles_in_provider_order() async {
        let appState = AllocatedUnfairLock<AppState>(initialState: .init())
        let sut = AIUsageService(.testDependencies(
            appStateClient: .testDependency(appState),
            dataClient: fileDataClient([
                ".codex/auth.json": codexAuthJSON,
                ".grok/auth.json": grokAuthJSON,
            ]),
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { _ in response(401) }
            }
        ))
        await sut.refresh()
        let bundles = appState.withLock(\.metrics.latestValue?.aiUsageBundles)
        #expect(bundles == [
            AIUsageBundle(provider: .codex, status: .signInRequired, lastUpdatedDate: .distantPast),
            AIUsageBundle(provider: .grok, status: .signInRequired, lastUpdatedDate: .distantPast),
        ])
    }

    @Test(arguments: [
        (Double?.none, AIUsageWindow.Kind.weekly),
        (18_000, .fiveHour),
        (604_800, .weekly),
        (2_592_000, .monthly),
    ])
    func kind_ofWindowSeconds_classifies_duration(seconds: Double?, expected: AIUsageWindow.Kind) {
        #expect(AIUsageService.kind(ofWindowSeconds: seconds) == expected)
    }
}

struct AIUsageServiceAntigravityTests {
    private let usageJSON = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    { "id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
                      "remaining_fraction": 0.5, "reset_time": "2026-12-08T06:17:45Z" },
                    { "id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h",
                      "remaining_fraction": 0.75, "reset_time": "2026-12-03T07:03:13Z" }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    { "id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.25 },
                    { "id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h",
                      "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z" }
                  ]
                }
              ]
            }
          }
        }
        """

    @Test
    func fetchAntigravityUsage_maps_cli_groups_to_bundles() async {
        let calls = AllocatedUnfairLock<[(URL, [String])]>(initialState: [])
        let sut = AIUsageService(.testDependencies(
            fileManagerClient: testDependency(of: FileManagerClient.self) {
                $0.fileExists = { $0 == "/opt/homebrew/bin/agy" }
            },
            processClient: testDependency(of: ProcessClient.self) { [usageJSON] in
                $0.output = { url, arguments, _ in
                    calls.withLock { $0.append((url, arguments)) }
                    return Data(usageJSON.utf8)
                }
            }
        ))
        #expect(sut.sourceStates().first { $0.source == .antigravity }?.isDetected == true)
        let bundles = AIUsageService.sorted(await sut.fetchAntigravityUsage())
        #expect(bundles == [
            AIUsageBundle(
                provider: .antigravity,
                accountID: "claude-and-gpt-models",
                accountName: "Claude and GPT",
                status: .available([
                    AIUsageWindow(kind: .weekly, percentage: 75),
                    AIUsageWindow(kind: .fiveHour, percentage: 0),
                ]),
                lastUpdatedDate: .distantPast
            ),
            AIUsageBundle(
                provider: .antigravity,
                accountID: "gemini-models",
                accountName: "Gemini",
                status: .available([
                    AIUsageWindow(kind: .weekly, percentage: 50, resetDate: Date(timeIntervalSince1970: 1_796_710_665)),
                    AIUsageWindow(kind: .fiveHour, percentage: 25, resetDate: Date(timeIntervalSince1970: 1_796_281_393)),
                ]),
                lastUpdatedDate: .distantPast
            ),
        ])
        let recordedCalls = calls.withLock(\.self)
        #expect(recordedCalls.map { $0.0 } == [URL(filePath: "/opt/homebrew/bin/agy")])
        #expect(recordedCalls.map { $0.1 } == [["usage", "--json"]])
    }

    @Test
    func fetchAntigravityUsage_reports_failed_row_when_cli_fails() async {
        let sut = AIUsageService(.testDependencies(
            fileManagerClient: testDependency(of: FileManagerClient.self) {
                $0.fileExists = { $0 == "/usr/local/bin/agy" }
            }
        ))
        #expect(await sut.fetchAntigravityUsage() == [
            AIUsageBundle(provider: .antigravity, status: .failed, lastUpdatedDate: .distantPast),
        ])
    }

    @Test
    func fetchAntigravityUsage_returns_empty_when_cli_is_missing() async {
        let sut = AIUsageService(.testDependencies())
        #expect(await sut.fetchAntigravityUsage().isEmpty)
    }
}

struct AIUsageServiceOpenCodexTests {
    private func response(_ statusCode: Int, _ body: String = "{}") -> (Data, URLResponse) {
        let url = URL(string: "https://example.com")!
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!)
    }

    @Test
    func fetchOpenCodexUsage_maps_pool_accounts_and_skips_main_account() async throws {
        let requests = AllocatedUnfairLock<[URLRequest]>(initialState: [])
        let sut = AIUsageService(.testDependencies(
            dataClient: testDependency(of: DataClient.self) {
                $0.read = { url in
                    switch url.lastPathComponent {
                    case "runtime-port.json": Data(#"{ "port": 10200 }"#.utf8)
                    case "admin-api-token": Data("ocx_admin_token\n".utf8)
                    default: throw CocoaError(.fileReadNoSuchFile)
                    }
                }
            },
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { request in
                    requests.withLock { $0.append(request) }
                    guard request.url?.path() == "/api/codex-auth/accounts" else {
                        return response(200, #"{ "accounts": [] }"#)
                    }
                    return response(200, """
                        {
                          "accounts": [
                            { "id": "main", "email": "main@example.com", "isMain": true, "quota": { "weeklyPercent": 1 } },
                            { "id": "sub", "alias": "sub-1", "email": "sub@example.com",
                              "quota": { "shortPercent": 20, "shortResetAt": 1790000000, "weeklyPercent": 70 } },
                            { "id": "expired", "email": "expired@example.com", "needsReauth": true, "quota": null }
                          ]
                        }
                        """)
                }
            }
        ))
        let bundles = await sut.fetchOpenCodexUsage()
        #expect(AIUsageService.sorted(bundles) == [
            AIUsageBundle(
                provider: .codex,
                accountID: "openCodex/expired",
                accountName: "expired@example.com",
                status: .signInRequired,
                lastUpdatedDate: .distantPast
            ),
            AIUsageBundle(
                provider: .codex,
                accountID: "openCodex/sub",
                accountName: "sub-1",
                status: .available([
                    AIUsageWindow(kind: .fiveHour, percentage: 20, resetDate: Date(timeIntervalSince1970: 1_790_000_000)),
                    AIUsageWindow(kind: .weekly, percentage: 70),
                ]),
                lastUpdatedDate: .distantPast
            ),
        ])
        let recordedRequests = requests.withLock(\.self)
        #expect(recordedRequests.count == 4)
        #expect(recordedRequests.allSatisfy { $0.url?.host() == "127.0.0.1" && $0.url?.port == 10200 })
        #expect(recordedRequests.allSatisfy { $0.value(forHTTPHeaderField: "x-opencodex-api-key") == "ocx_admin_token" })
    }

    @Test
    func fetchOpenCodexUsage_returns_empty_when_proxy_is_not_running() async {
        let sut = AIUsageService(.testDependencies())
        #expect(await sut.fetchOpenCodexUsage().isEmpty)
    }

    @Test
    func windows_fromOpenCodexQuota_includes_model_scoped_windows() {
        let quota = OpenCodexAccountsResponse.Quota(
            fiveHourPercent: FlexibleNumber(10),
            fiveHourResetAt: FlexibleNumber(1_790_000_000_000),
            weeklyPercent: FlexibleNumber(30),
            customWindows: [.init(label: "Opus", percent: FlexibleNumber(50))]
        )
        #expect(AIUsageService.windows(from: quota) == [
            AIUsageWindow(kind: .fiveHour, percentage: 10, resetDate: Date(timeIntervalSince1970: 1_790_000_000)),
            AIUsageWindow(kind: .weekly, percentage: 30),
            AIUsageWindow(kind: .weeklyModel("Opus"), percentage: 50),
        ])
    }

    @Test
    func fetchOpenCodexUsage_adds_quota_pool_routes_without_account_endpoint_routes() async {
        let sut = AIUsageService(.testDependencies(
            httpClient: testDependency(of: HTTPClient.self) { [self] in
                $0.data = { request in
                    guard request.url?.path() == "/api/quota-pool" else {
                        return response(200, #"{ "accounts": [] }"#)
                    }
                    return response(200, """
                        {
                          "schema": "ocx.quota-pool/1",
                          "providers": [
                            { "provider": "anthropic", "accounts": [ { "accountRef": "acct_a", "state": "available",
                              "windows": [ { "kind": "weekly", "label": "Weekly", "usedPercent": 1 } ] } ], "pooled": { "windows": [] } },
                            { "provider": "openai", "accounts": [], "pooled": { "windows": [ { "kind": "weekly", "label": "Weekly", "usedPercent": 2 } ] } },
                            { "provider": "claude-cli", "accounts": [ { "accountRef": "acct_c", "state": "available",
                              "windows": [ { "kind": "burst_5h", "label": "5-hour", "usedPercent": 3 } ] } ], "pooled": { "windows": [] } },
                            { "provider": "cursor", "accounts": [ { "accountRef": "acct_cursor", "label": "o1a2b3c", "state": "available",
                              "windows": [ { "kind": "monthly", "label": "Monthly", "usedPercent": 40, "resetsAt": "2026-12-31T00:00:00.000Z" } ] } ],
                              "pooled": { "windows": [] } },
                            { "provider": "google-antigravity", "accounts": [
                              { "accountRef": "acct_g1", "label": "o111111", "state": "available",
                                "windows": [ { "kind": "custom", "label": "Gem", "usedPercent": 25 } ] },
                              { "accountRef": "acct_g2", "label": "o222222", "state": "reauth", "windows": [] }
                            ], "pooled": { "windows": [] } },
                            { "provider": "minimax", "accounts": [],
                              "pooled": { "windows": [ { "kind": "burst_5h", "label": "5-hour", "used": 30, "limit": 120 } ] } },
                            { "provider": "kimi", "accounts": [ { "accountRef": "acct_k", "state": "unknown", "windows": [] } ], "pooled": { "windows": [] } }
                          ]
                        }
                        """)
                }
            }
        ))
        let bundles = AIUsageService.sorted(await sut.fetchOpenCodexUsage(excludingLoginsOf: [.claudeCode]))
        #expect(bundles == [
            AIUsageBundle(
                provider: .openCodexRoute,
                accountID: "openCodex/cursor/acct_cursor",
                routeName: "cursor",
                status: .available([
                    AIUsageWindow(kind: .monthly, percentage: 40, resetDate: Date(timeIntervalSince1970: 1_798_675_200)),
                ]),
                lastUpdatedDate: .distantPast
            ),
            AIUsageBundle(
                provider: .openCodexRoute,
                accountID: "openCodex/google-antigravity/acct_g1",
                accountName: "o111111",
                routeName: "google-antigravity",
                status: .available([AIUsageWindow(kind: .custom("Gem"), percentage: 25)]),
                lastUpdatedDate: .distantPast
            ),
            AIUsageBundle(
                provider: .openCodexRoute,
                accountID: "openCodex/google-antigravity/acct_g2",
                accountName: "o222222",
                routeName: "google-antigravity",
                status: .signInRequired,
                lastUpdatedDate: .distantPast
            ),
            AIUsageBundle(
                provider: .openCodexRoute,
                accountID: "openCodex/kimi/acct_k",
                routeName: "kimi",
                status: .failed,
                lastUpdatedDate: .distantPast
            ),
            AIUsageBundle(
                provider: .openCodexRoute,
                accountID: "openCodex/minimax",
                routeName: "minimax",
                status: .available([AIUsageWindow(kind: .fiveHour, percentage: 25)]),
                lastUpdatedDate: .distantPast
            ),
        ])
        let unfiltered = await sut.fetchOpenCodexUsage()
        #expect(unfiltered.contains { $0.routeName == "claude-cli" })
    }

    @Test
    func bundles_fromQuotaPool_ignores_unknown_schema() {
        let pool = OpenCodexQuotaPoolResponse(
            schema: "ocx.quota-pool/2",
            providers: [
                .init(provider: "cursor", pooled: .init(windows: [.init(kind: "weekly", usedPercent: FlexibleNumber(5))])),
            ]
        )
        #expect(AIUsageService.bundles(from: pool, excluding: [], lastUpdatedDate: .distantPast).isEmpty)
    }

    @Test
    func windows_fromQuotaPool_maps_kinds_and_derives_percentages() {
        let poolWindows: [OpenCodexQuotaPoolResponse.Window] = [
            .init(kind: "daily", label: "Daily", usedPercent: FlexibleNumber(10)),
            .init(kind: "weekly", label: "Weekly (Opus)", usedPercent: FlexibleNumber(20), scopeModel: "Opus"),
            .init(kind: "credits", label: "USD credits", used: FlexibleNumber(5), limit: FlexibleNumber(20)),
            .init(kind: "custom", label: "Claude CLI limit", exhausted: true),
            .init(kind: "credits", label: "Unlimited", used: FlexibleNumber(5)),
            .init(kind: "weekly", label: "Weekly", usedPercent: FlexibleNumber(150)),
        ]
        #expect(AIUsageService.windows(from: poolWindows) == [
            AIUsageWindow(kind: .daily, percentage: 10),
            AIUsageWindow(kind: .weeklyModel("Opus"), percentage: 20),
            AIUsageWindow(kind: .custom("USD credits"), percentage: 25),
            AIUsageWindow(kind: .custom("Claude CLI limit"), percentage: 100),
            AIUsageWindow(kind: .weekly, percentage: 100),
        ])
    }

    @Test
    func sourceStates_enables_detected_sources_unless_overridden() {
        let storage = UserDefaultsClient.storage()
        let sut = AIUsageService(.testDependencies(
            dataClient: testDependency(of: DataClient.self) {
                $0.read = { url in
                    guard url.path().hasSuffix(".codex/auth.json") else { throw CocoaError(.fileReadNoSuchFile) }
                    return Data(#"{ "tokens": { "access_token": "token" } }"#.utf8)
                }
            },
            fileManagerClient: testDependency(of: FileManagerClient.self) {
                $0.fileExists = { $0.hasSuffix(".opencodex") }
            },
            userDefaultsClient: storage.client
        ))
        #expect(sut.sourceStates() == [
            AIUsageSourceState(source: .claudeCode, isDetected: false, isEnabled: false),
            AIUsageSourceState(source: .codex, isDetected: true, isEnabled: true),
            AIUsageSourceState(source: .grok, isDetected: false, isEnabled: false),
            AIUsageSourceState(source: .antigravity, isDetected: false, isEnabled: false),
            AIUsageSourceState(source: .openCodex, isDetected: true, isEnabled: true),
        ])
        sut.setSource(.codex, isEnabled: false)
        sut.setSource(.grok, isEnabled: true)
        #expect(sut.sourceStates().map(\.isEnabled) == [false, false, true, false, true])
    }

    @Test
    func refresh_skips_disabled_sources() async {
        let storage = UserDefaultsClient.storage()
        let appState = AllocatedUnfairLock<AppState>(initialState: .init())
        let requestCount = AllocatedUnfairLock(initialState: 0)
        let sut = AIUsageService(.testDependencies(
            appStateClient: .testDependency(appState),
            dataClient: testDependency(of: DataClient.self) {
                $0.read = { _ in Data(#"{ "tokens": { "access_token": "token" } }"#.utf8) }
            },
            httpClient: testDependency(of: HTTPClient.self) {
                $0.data = { _ in
                    requestCount.withLock { $0 += 1 }
                    throw URLError(.cannotConnectToHost)
                }
            },
            userDefaultsClient: storage.client
        ))
        sut.setSource(.codex, isEnabled: false)
        await sut.refresh()
        #expect(requestCount.withLock(\.self) == 0)
        #expect(appState.withLock(\.metrics.latestValue?.aiUsageBundles) == [])
    }
}

struct AIUsageServiceIdentityTests {
    @Test
    func fetchOpenCodexUsage_hides_account_matching_local_grok_login() async {
        let grokAuthJSON = #"{ "https://auth.x.ai::client": { "key": "token", "user_id": "user-1" } }"#
        let localHash = AIUsageService.identityHash(of: "user-1")
        let sameID = String(localHash.prefix(8))
        let sut = AIUsageService(.testDependencies(
            dataClient: testDependency(of: DataClient.self) {
                $0.read = { url in
                    guard url.path().hasSuffix(".grok/auth.json") else { throw CocoaError(.fileReadNoSuchFile) }
                    return Data(grokAuthJSON.utf8)
                }
            },
            httpClient: testDependency(of: HTTPClient.self) {
                $0.data = { request in
                    let body = request.url?.query()?.contains("xai") == true
                        ? #"{ "accounts": [ { "id": "\#(sameID)", "quota": { "weeklyPercent": 1 } }, { "id": "other123", "quota": { "weeklyPercent": 2 } } ] }"#
                        : #"{ "accounts": [] }"#
                    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(body.utf8), response)
                }
            }
        ))
        let bundles = await sut.fetchOpenCodexUsage(excludingLoginsOf: [.grok])
        #expect(bundles.map(\.accountID) == ["openCodex/other123"])
        let unfiltered = await sut.fetchOpenCodexUsage()
        #expect(unfiltered.count == 2)
    }

    @Test(arguments: [
        ("20b539dd", true),
        ("20b539dd-1", true),
        ("20b539dd00000000000000000000000f", false),
        ("abc", false),
        ("ffffffff", false),
    ])
    func isSameIdentity_matches_hash_prefix(accountID: String, expected: Bool) {
        let hash = "20b539dd00000000000000000000000000000000000000000000000000000000"
        #expect(AIUsageService.isSameIdentity(openCodexAccountID: accountID, identityHash: hash) == expected)
    }
}
