/*
 AIUsageProvider.cs
 RunnerDuck.AIUsage

 Created by duks93 on 2026/10/06.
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

namespace RunnerDuck.AIUsage;

public enum AIUsageProvider
{
    ClaudeCode,
    Codex,
    Grok,
    Antigravity,
    OpenCodexRoute,
}

public enum AIUsageSource
{
    ClaudeCode,
    Codex,
    Grok,
    Antigravity,
    OpenCodex,
}

public static class AIUsageProviderExtensions
{
    public static string RawValue(this AIUsageProvider provider) => provider switch
    {
        AIUsageProvider.ClaudeCode => "claudeCode",
        AIUsageProvider.Codex => "codex",
        AIUsageProvider.Grok => "grok",
        AIUsageProvider.Antigravity => "antigravity",
        AIUsageProvider.OpenCodexRoute => "openCodexRoute",
        _ => throw new ArgumentOutOfRangeException(nameof(provider)),
    };

    public static string DisplayName(this AIUsageProvider provider) => provider switch
    {
        AIUsageProvider.ClaudeCode => "Claude Code",
        AIUsageProvider.Codex => "Codex",
        AIUsageProvider.Grok => "Grok",
        AIUsageProvider.Antigravity => "Antigravity",
        AIUsageProvider.OpenCodexRoute => "opencodex",
        _ => throw new ArgumentOutOfRangeException(nameof(provider)),
    };

    public static string RouteDisplayName(string route) => route switch
    {
        "anthropic2" => "Claude Code 2",
        "antigravity-acp" => "Antigravity ACP",
        "claude-cli" => "Claude Code CLI",
        "command-code" => "Command Code",
        "dsh-account" => "DSH",
        "google-antigravity" => "Antigravity",
        "minimax" => "MiniMax",
        "workbuddy-ai" => "WorkBuddy",
        _ => string.Join(' ', route
            .Split(['-', '_'], StringSplitOptions.RemoveEmptyEntries)
            .Select(word => char.ToUpperInvariant(word[0]) + word[1..])),
    };

    public static AIUsageProvider? Provider(this AIUsageSource source) => source switch
    {
        AIUsageSource.ClaudeCode => AIUsageProvider.ClaudeCode,
        AIUsageSource.Codex => AIUsageProvider.Codex,
        AIUsageSource.Grok => AIUsageProvider.Grok,
        AIUsageSource.Antigravity => AIUsageProvider.Antigravity,
        _ => null,
    };
}
