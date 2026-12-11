using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ChatGPTUsage.Windows;

internal static class CodexUsageService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    internal static Task SignInAsync(string executable) =>
        CodexCliCommand.RunAsync(executable, "login", captureOutput: false,
            limit: TimeSpan.FromMinutes(5), workingDirectory: Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));

    public static async Task<UsageSnapshot> FetchAsync(
        CancellationToken cancellationToken = default,
        TimeSpan? optionalUsageTimeout = null,
        Action<UsageSnapshot>? onQuota = null)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromSeconds(30));
        using var usageTimeout = new CancellationTokenSource();
        using var readTimeout = CancellationTokenSource.CreateLinkedTokenSource(timeout.Token, usageTimeout.Token);
        var executable = FindExecutable();
        var startInfo = new ProcessStartInfo
        {
            FileName = Path.GetExtension(executable).Equals(".cmd", StringComparison.OrdinalIgnoreCase)
                ? Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe"
                : executable,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
        };
        if (Path.GetExtension(executable).Equals(".cmd", StringComparison.OrdinalIgnoreCase))
        {
            startInfo.ArgumentList.Add("/c");
            startInfo.ArgumentList.Add(executable);
        }
        startInfo.ArgumentList.Add("app-server");
        startInfo.ArgumentList.Add("--stdio");

        using var process = new Process { StartInfo = startInfo };
        try
        {
            if (!process.Start()) throw new InvalidOperationException("Could not start Codex.");
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            throw new InvalidOperationException("Codex CLI was not found. Install Codex or set CODEX_EXECUTABLE.", error);
        }

        // Do not cancel the stderr drain with the request timeout. The process
        // is terminated in finally, which closes the stream; canceling this
        // task can otherwise mask the useful timeout error below.
        var standardError = process.StandardError.ReadToEndAsync();
        try
        {
            await WriteAsync(process.StandardInput, new
            {
                id = 1,
                method = "initialize",
                @params = new
                {
                    clientInfo = new { name = "chatgpt_usage_windows", title = "ChatGPT Usage", version = "1.0.0" },
                    capabilities = new { experimentalApi = true }
                }
            });

            RateLimitsResponse? rateLimits = null;
            AccountUsageResponse? accountUsage = null;
            var usageFinished = false;
            string? quotaError = null;
            while (true)
            {
                string? line;
                try
                {
                    line = await process.StandardOutput.ReadLineAsync(readTimeout.Token);
                }
                catch (OperationCanceledException) when ((rateLimits is not null || quotaError is not null)
                    && !cancellationToken.IsCancellationRequested)
                {
                    // Keep valid quota data even if optional token statistics never arrive.
                    break;
                }
                if (line is null) break;
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                if (!root.TryGetProperty("id", out var idElement) || !idElement.TryGetInt32(out var id)) continue;

                if (quotaError is not null)
                {
                    if (id != 5) continue;
                    if (root.TryGetProperty("result", out var account) && account.ValueKind == JsonValueKind.Object &&
                        account.TryGetProperty("requiresOpenaiAuth", out var requiresAuth) && requiresAuth.ValueKind == JsonValueKind.True &&
                        account.TryGetProperty("account", out var identity) && identity.ValueKind == JsonValueKind.Null)
                        throw new CodexSignInRequiredException();
                    break;
                }

                if (root.TryGetProperty("error", out var errorElement))
                {
                    if (id == 4)
                    {
                        usageFinished = true;
                        if (rateLimits is not null) break;
                        continue;
                    }
                    var detail = errorElement.TryGetProperty("message", out var message)
                        ? message.GetString() ?? "Codex could not read usage data."
                        : "Codex could not read usage data.";
                    if (id != 3) throw new InvalidOperationException(detail);
                    // Keep unrelated quota errors separate from a confirmed signed-out account.
                    quotaError = detail;
                    await WriteAsync(process.StandardInput, new { id = 5, method = "account/read", @params = new { refreshToken = false } });
                    usageTimeout.CancelAfter(optionalUsageTimeout ?? TimeSpan.FromSeconds(2));
                    continue;
                }

                if (!root.TryGetProperty("result", out var result)) continue;
                if (id == 1)
                {
                    await WriteAsync(process.StandardInput, new { method = "initialized" });
                    await WriteAsync(process.StandardInput, new { id = 3, method = "account/rateLimits/read" });
                    await WriteAsync(process.StandardInput, new { id = 4, method = "account/usage/read" });
                }
                else if (id == 3)
                {
                    rateLimits = JsonSerializer.Deserialize<RateLimitsResponse>(result.GetRawText(), JsonOptions);
                    if (rateLimits is not null && !usageFinished) onQuota?.Invoke(MakeSnapshot(rateLimits, accountUsage));
                    usageTimeout.CancelAfter(optionalUsageTimeout ?? TimeSpan.FromSeconds(2));
                }
                else if (id == 4)
                {
                    try
                    {
                        accountUsage = JsonSerializer.Deserialize<AccountUsageResponse>(result.GetRawText(), JsonOptions);
                    }
                    catch (JsonException)
                    {
                        // A changed statistics payload must not break quota refreshes.
                    }
                    usageFinished = true;
                }

                if (rateLimits is not null && usageFinished) break;
            }

            if (quotaError is not null) throw new InvalidOperationException(quotaError);
            if (rateLimits is null)
            {
                throw new InvalidOperationException("Codex returned usage data in an unexpected format.");
            }

            return MakeSnapshot(rateLimits, accountUsage);
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested && !cancellationToken.IsCancellationRequested)
        {
            throw new TimeoutException("Codex took too long to return usage data.");
        }
        finally
        {
            if (!process.HasExited) process.Kill(entireProcessTree: true);
            _ = await standardError;
        }
    }

    private static UsageSnapshot MakeSnapshot(RateLimitsResponse response, AccountUsageResponse? accountUsage)
    {
        var limitsById = response.RateLimitsByLimitId;
        if (limitsById is null || limitsById.Count == 0)
            limitsById = new() { [response.RateLimits.LimitId ?? "codex"] = response.RateLimits };
        return new UsageSnapshot(response.RateLimits, limitsById, response.RateLimitResetCredits,
            accountUsage, response.OrdinaryUsageAllowed).RestoreLimitIds();
    }

    private static async Task WriteAsync(StreamWriter writer, object message)
    {
        await writer.WriteLineAsync(JsonSerializer.Serialize(message, JsonOptions));
        await writer.FlushAsync();
    }

    internal static string FindExecutable()
    {
        if (AppSettings.CodexExecutablePath is { } selected) return selected;
        var configured = Environment.GetEnvironmentVariable("CODEX_EXECUTABLE");
        if (!string.IsNullOrWhiteSpace(configured) && File.Exists(configured)) return configured;

        var standaloneCodex = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Programs",
            "OpenAI",
            "Codex",
            "bin",
            "codex.exe");
        if (File.Exists(standaloneCodex)) return standaloneCodex;

        var npmCodex = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "npm",
            "codex.cmd");
        if (File.Exists(npmCodex)) return npmCodex;

        var windowsApps = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            "WindowsApps");
        try
        {
            var packagedCodex = Directory.EnumerateDirectories(windowsApps, "OpenAI.Codex*")
                .OrderByDescending(Path.GetFileName)
                .Select(directory => Path.Combine(directory, "app", "resources", "codex.exe"))
                .FirstOrDefault(File.Exists);
            if (packagedCodex is not null) return packagedCodex;
        }
        catch (Exception error) when (error is UnauthorizedAccessException or IOException)
        {
            // Fall back to a Codex CLI installed on PATH.
        }

        return configured ?? "codex.exe";
    }
}

internal sealed class CodexSignInRequiredException()
    : InvalidOperationException("Sign in with ChatGPT in Settings to see your usage.")
{
}

internal sealed class RateLimitsResponse
{
    public bool? OrdinaryUsageAllowed { get; init; }
    public RateLimitSnapshot RateLimits { get; init; } = new();
    public Dictionary<string, RateLimitSnapshot>? RateLimitsByLimitId { get; init; }
    public RateLimitResetCreditsSummary? RateLimitResetCredits { get; init; }
}

internal sealed class RateLimitResetCreditsSummary
{
    public long AvailableCount { get; init; }
    public List<RateLimitResetCredit>? Credits { get; init; }
    public long? NextExpiration => Credits?
        .Where(credit => credit is { Status: "available", ExpiresAt: not null })
        .Select(credit => credit.ExpiresAt)
        .Min();
}

internal sealed class RateLimitResetCredit
{
    public long? ExpiresAt { get; init; }
    public string Status { get; init; } = "unknown";
    public string? Title { get; init; }
}

internal sealed class RateLimitSnapshot
{
    public string? LimitId { get; init; }
    public string? LimitName { get; init; }
    public string? PlanType { get; init; }
    public string? RateLimitReachedType { get; init; }
    public RateLimitWindow? Primary { get; init; }
    public RateLimitWindow? Secondary { get; init; }
    public CreditsSnapshot? Credits { get; init; }

    [JsonIgnore]
    public string? FallbackLimitId { get; set; }

    private string? EffectiveLimitId => string.IsNullOrWhiteSpace(LimitId) ? FallbackLimitId : LimitId;
    public bool IsLunaReserve => IsReserveName(EffectiveLimitId) || IsReserveName(LimitName);
    public string DisplayName => IsLunaReserve ? "Luna Reserve" : !string.IsNullOrWhiteSpace(LimitName)
        ? LimitName
        : EffectiveLimitId is null or "codex" ? "Codex" : EffectiveLimitId.Replace("_", " ");
    public RateLimitWindow? FiveHourWindow => new[] { Primary, Secondary }.FirstOrDefault(window => window?.WindowDurationMins == 300);
    public RateLimitWindow? WeeklyWindow => new[] { Primary, Secondary }.FirstOrDefault(window => window?.WindowDurationMins == 10_080);

    private static bool IsReserveName(string? value) =>
        string.Equals(value?.Trim().Replace('_', '-'), "gpt-reserve", StringComparison.OrdinalIgnoreCase);
}

internal sealed class CreditsSnapshot
{
    public bool HasCredits { get; init; }
    public bool Unlimited { get; init; }
    public string? Balance { get; init; }
}

internal sealed class RateLimitWindow
{
    public int UsedPercent { get; init; }
    public long? WindowDurationMins { get; init; }
    public long? ResetsAt { get; init; }
}

internal sealed class AccountUsageResponse
{
    public AccountTokenUsageSummary Summary { get; init; } = new();
}

internal sealed class AccountTokenUsageSummary
{
    public long? CurrentStreakDays { get; init; }
    public long? LifetimeTokens { get; init; }
}

internal sealed record UsageSnapshot(
    RateLimitSnapshot DefaultRateLimits,
    Dictionary<string, RateLimitSnapshot> RateLimitsById,
    RateLimitResetCreditsSummary? RateLimitResetCredits,
    AccountUsageResponse? AccountUsage,
    bool? OrdinaryUsageAllowed)
{
    [JsonIgnore]
    public RateLimitSnapshot CodexRateLimits => RateLimitsById.GetValueOrDefault("codex") ?? DefaultRateLimits;
    [JsonIgnore]
    public IEnumerable<RateLimitSnapshot> AdditionalRateLimits => RateLimitsById
        .Where(pair => pair.Key != "codex")
        .Select(pair => pair.Value)
        .OrderBy(limit => limit.DisplayName, StringComparer.CurrentCultureIgnoreCase);

    internal UsageSnapshot RestoreLimitIds()
    {
        foreach (var (id, limit) in RateLimitsById) limit.FallbackLimitId = id;
        return this;
    }
}
