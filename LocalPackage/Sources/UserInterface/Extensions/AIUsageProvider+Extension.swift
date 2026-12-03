/*
 AIUsageProvider+Extension.swift
 UserInterface

 Created by duks93 on 2026/09/25.
 Copyright 2026 Kyome22 (Takuto Nakamura)
 Modified for RunnerDuck by duks93, 2026.

 Licensed under the Apache License, Version 2.0 (the "License");
 you may not use this file except in compliance with the License.
 You may obtain a copy of the License at

 http://www.apache.org/licenses/LICENSE-2.0

 Unless required by applicable law or agreed to in writing, software
 distributed under the License is distributed on an "AS IS" BASIS,
 WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 See the License for the specific language governing permissions and
 limitations under the License.
 */

import DataSource

extension AIUsageProvider {
    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .openCodexRoute: "opencodex"
        }
    }

    var symbolName: String {
        switch self {
        case .claudeCode: "asterisk"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .grok: "bolt"
        case .antigravity: "sparkles"
        case .openCodexRoute: "point.3.connected.trianglepath.dotted"
        }
    }

    static func routeDisplayName(_ route: String) -> String {
        switch route {
        case "anthropic2": "Claude Code 2"
        case "antigravity-acp": "Antigravity ACP"
        case "claude-cli": "Claude Code CLI"
        case "command-code": "Command Code"
        case "dsh-account": "DSH"
        case "google-antigravity": "Antigravity"
        case "minimax": "MiniMax"
        case "workbuddy-ai": "WorkBuddy"
        default:
            route
                .split(whereSeparator: { $0 == "-" || $0 == "_" })
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        }
    }
}

extension AIUsageBundle {
    var providerDisplayName: String {
        guard provider == .openCodexRoute, let routeName else { return provider.displayName }
        return AIUsageProvider.routeDisplayName(routeName)
    }

    var displayName: String {
        accountName.map { "\(providerDisplayName) · \($0)" } ?? providerDisplayName
    }
}

extension AIUsageSource {
    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .openCodex: "opencodex"
        }
    }
}
