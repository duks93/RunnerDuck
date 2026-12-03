/*
 AIUsageEnvironment.cs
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

using System.Diagnostics;
using System.Text;

namespace RunnerDuck.AIUsage;

public sealed class AIUsageEnvironment
{
    public required string HomeDirectory { get; init; }
    public required Func<string, byte[]?> ReadFile { get; init; }
    public required Func<string, bool> PathExists { get; init; }
    public required HttpClient Http { get; init; }
    public required Func<DateTimeOffset> Now { get; init; }
    public Action<string> Log { get; init; } = _ => { };
    public Func<string, string?> FindExecutable { get; init; } = _ => null;
    public Func<string, IReadOnlyList<string>, TimeSpan, CancellationToken, Task<string>> RunProcessAsync { get; init; } =
        (_, _, _, _) => throw new InvalidOperationException("Processes are unavailable.");

    public static AIUsageEnvironment Live(Action<string> log) => new()
    {
        FindExecutable = FindExecutableOnPath,
        RunProcessAsync = RunLiveProcessAsync,
        HomeDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        ReadFile = path =>
        {
            try
            {
                return File.ReadAllBytes(path);
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                return null;
            }
        },
        PathExists = path => Directory.Exists(path) || File.Exists(path),
        Http = new HttpClient { Timeout = TimeSpan.FromSeconds(10) },
        Now = () => DateTimeOffset.Now,
        Log = log,
    };

    private static string? FindExecutableOnPath(string name)
    {
        var wingetLinks = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Microsoft",
            "WinGet",
            "Links"
        );
        var directories = new[]
            {
                Environment.GetEnvironmentVariable("PATH"),
                Environment.GetEnvironmentVariable("PATH", EnvironmentVariableTarget.User),
                Environment.GetEnvironmentVariable("PATH", EnvironmentVariableTarget.Machine),
            }
            .SelectMany(path => (path ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            .Append(wingetLinks)
            .Select(Environment.ExpandEnvironmentVariables)
            .Distinct(StringComparer.OrdinalIgnoreCase);
        return directories
            .Select(directory => Path.Combine(directory, $"{name}.exe"))
            .FirstOrDefault(File.Exists);
    }

    private static async Task<string> RunLiveProcessAsync(
        string fileName,
        IReadOnlyList<string> arguments,
        TimeSpan timeout,
        CancellationToken cancellationToken
    )
    {
        var startInfo = new ProcessStartInfo(fileName)
        {
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
        };
        foreach (var argument in arguments)
        {
            startInfo.ArgumentList.Add(argument);
        }
        using var process = Process.Start(startInfo) ?? throw new InvalidOperationException($"{fileName} did not start.");
        process.StandardInput.Close();
        using var timeoutSource = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutSource.CancelAfter(timeout);
        try
        {
            var output = process.StandardOutput.ReadToEndAsync(timeoutSource.Token);
            var error = process.StandardError.ReadToEndAsync(timeoutSource.Token);
            await process.WaitForExitAsync(timeoutSource.Token);
            await error;
            return process.ExitCode == 0
                ? await output
                : throw new InvalidOperationException($"{Path.GetFileName(fileName)} exited with code {process.ExitCode}.");
        }
        catch (OperationCanceledException)
        {
            try
            {
                process.Kill(entireProcessTree: true);
            }
            catch (InvalidOperationException)
            {
            }
            cancellationToken.ThrowIfCancellationRequested();
            throw new TimeoutException($"{Path.GetFileName(fileName)} did not finish within {timeout.TotalSeconds:0} seconds.");
        }
    }
}
