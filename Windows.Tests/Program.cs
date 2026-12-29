using ChatGPTUsage.Windows;
using System.Text.Json;

var checks = 0;
void Check(bool condition, string description)
{
    if (!condition) throw new Exception(description);
    checks++;
}
void RejectChecksum(string text, UpdateAssetInfo asset)
{
    try { UpdateInstaller.VerifyChecksumFile(text, asset); }
    catch (InvalidDataException) { checks++; return; }
    throw new Exception("Accepted invalid checksum: " + text);
}

const string name = "ChatGPTUsage-Setup-1.0.25.exe";
var digest = new string('a', 64);
UpdateAssetInfo Asset(string file) => new(file,
    "https://github.com/asetho/ChatGPT-Usage/releases/download/v1.0.25/" + file, 90, "sha256:" + digest);
var installer = Asset(name);
var checksum = Asset(name + ".sha256");
var release = new UpdateCheckService.GitHubRelease("v1.0.25",
    "https://github.com/asetho/ChatGPT-Usage/releases/tag/v1.0.25", [installer, checksum]);
AvailableUpdateInfo? Parse(UpdateCheckService.GitHubRelease value) => UpdateCheckService.AvailableUpdate(value, new Version(1, 0, 24));

Check(Parse(release)?.Package?.Installer == installer, "Valid release did not offer installation");
Check(UpdateCheckService.AvailableUpdate(release, new Version(1, 0, 25)) is null, "Offered current version");
Check(UpdateCheckService.AvailableUpdate(release, new Version(1, 0, 26)) is null, "Offered older version");
Check(Parse(release with { Assets = null }) is { Package: null }, "Missing assets must retain manual release link");
Check(Parse(release with { Assets = [installer] }) is { Package: null }, "Accepted missing checksum");
Check(Parse(release with { Assets = [installer, installer, checksum] }) is { Package: null }, "Accepted duplicate installer");
foreach (var value in new[] {
    installer with { DownloadUrl = "https://example.com/" + name },
    installer with { DownloadUrl = installer.DownloadUrl.Replace("asetho", "other") },
    installer with { DownloadUrl = installer.DownloadUrl + "?download=1" },
    installer with { Digest = null }, installer with { Digest = "sha256:" + new string('g', 64) },
    installer with { Size = 0 }, installer with { Size = 600L * 1024 * 1024 }
}) Check(Parse(release with { Assets = [value, checksum] }) is { Package: null }, "Accepted invalid installer metadata");
foreach (var value in new[] {
    release with { HtmlUrl = release.HtmlUrl.Replace("asetho", "other") },
    release with { HtmlUrl = release.HtmlUrl.Replace("github.com", "github.com:444") },
    release with { Draft = true }, release with { Prerelease = true }, release with { TagName = "v+1.0.25" }
}) Check(Parse(value) is null, "Accepted invalid release");
UpdateInstaller.VerifyChecksumFile($"{digest}  {name}\n", installer);
UpdateInstaller.VerifyChecksumFile($"{digest.ToUpperInvariant()} *{name}\n", installer);
checks += 2;
RejectChecksum($"{digest}  wrong.exe", installer);
RejectChecksum($"{new string('b', 64)}  {name}", installer);
RejectChecksum($"{digest}  {name}\nextra", installer);
RejectChecksum("invalid", installer);
foreach (var url in new[] { "https://github.com/file", "https://release-assets.githubusercontent.com/file?signature=example", "https://objects.githubusercontent.com/file" })
    Check(UpdateInstaller.IsAllowedDownloadUri(new Uri(url)), "Rejected GitHub download host");
foreach (var url in new[] { "http://github.com/file", "https://github.com:444/file", "https://user@github.com/file", "https://github.com.example.com/file", "file:///tmp/package.exe" })
    Check(!UpdateInstaller.IsAllowedDownloadUri(new Uri(url)), "Accepted unsafe redirect");
Console.WriteLine($"PASS: {checks} update checks");

var checksBeforeCodexCli = checks;
Check(CodexCliUpdateService.ParseVersion("codex-cli 0.174.0\r\n") == new Version(0, 174, 0), "Stable installed Codex version not recognized");
Check(CodexCliUpdateService.ParseVersion("codex-cli 0.175.0-alpha.1") is null, "Prerelease install treated as stable");
Check(CodexCliUpdateService.ParseVersionText("codex-cli 0.174.0-alpha.17\r\n") == "0.174.0-alpha.17",
    "Bundled prerelease version was not recognized for display");
Check(CodexCliUpdateService.ParseVersionText("codex-cli 0.174.0\r\nunexpected output") is null,
    "Extra output was accepted as a version label");
Check(CodexCliUpdateService.ParseRelease("""{"tag_name":"rust-v0.174.0","draft":false,"prerelease":false}""")?.Version
    == new Version(0, 174, 0), "Stable Codex release not recognized");
Check(CodexCliUpdateService.ParseRelease("""{"tag_name":"rust-v0.175.0-alpha.1","draft":false,"prerelease":true}""") is null,
    "Codex prerelease was offered");
Console.WriteLine($"PASS: {checks - checksBeforeCodexCli} Codex CLI release checks");

var culture = System.Globalization.CultureInfo.GetCultureInfo("en-US");
var checksBeforeCreditFormatting = checks;
Check(CreditBalanceFormatter.Format("60473.9179850000", culture) == "60,474", "Fractional credit balance did not round up");
Check(CreditBalanceFormatter.Format("60473.001", culture) == "60,474", "Fraction below half a credit did not round up");
Check(CreditBalanceFormatter.Format("60473", culture) == "60,473", "Whole credit balance changed");
Check(CreditBalanceFormatter.Format("0.001", culture) == "1", "Positive balance below one credit did not round up to one");
Check(CreditBalanceFormatter.Format("0", culture) == "0", "Zero credit balance did not display");
Check(CreditBalanceFormatter.Format("-1.25", culture) == "0", "Negative credit balance did not display as zero");
Check(CreditBalanceFormatter.Format("invalid", culture) is null, "Invalid credit balance was displayed");
Console.WriteLine($"PASS: {checks - checksBeforeCreditFormatting} credit formatting checks");

Check(!CreditUseIndicator.MayUseCredits(true, true, false, "12"), "Warning appeared while included usage was allowed");
Check(!CreditUseIndicator.MayUseCredits(null, true, false, "12"), "Warning inferred from missing permission data");
Check(CreditUseIndicator.MayUseCredits(false, true, false, "12.5"), "Missing warning when credits may be used");
Check(!CreditUseIndicator.MayUseCredits(false, true, false, "0"), "Warning appeared with no credit balance");
Check(!CreditUseIndicator.MayUseCredits(false, true, false, "-1"), "Warning appeared with negative balance");
Check(!CreditUseIndicator.MayUseCredits(false, true, false, "invalid"), "Warning appeared with invalid balance");
Check(!CreditUseIndicator.MayUseCredits(false, false, false, "12"), "Warning appeared without credits");
Check(!CreditUseIndicator.MayUseCredits(false, true, true, "12"), "Warning appeared for unlimited credits");
Console.WriteLine("PASS: 8 credit warning checks");

var dashboardChecks = checks;
foreach (var (tokens, label) in new (long?, string)[]
{
    (0, "0"), (null, "—"), (950, "950"), (1_500, "1.5K"), (2_000_000, "2M"),
    (978_400_000, "978M"), (77_550_000, "77.6M"), (1_290_000_000, "1.29B"),
    (2_750_000_000, "2.75B"), (11_400_000_000, "11.4B"),
    (999_500, "1M"), (999_499_999, "999M"), (999_500_000, "1B"),
})
    Check(DashboardUsage.TokenCount(tokens) == label, $"Expected {tokens} tokens to display as {label}");
var utcNow = new DateTimeOffset(2026, 12, 6, 18, 0, 0, TimeSpan.Zero);
Check(DashboardUsage.Remaining(int.MinValue) == 100 && DashboardUsage.Remaining(80) == 20,
    "Weekly usage did not clamp and convert to remaining");
Check(DashboardUsage.WeeklyLevel(21, false) == WeeklyUsageLevel.Normal &&
    DashboardUsage.WeeklyLevel(20, false) == WeeklyUsageLevel.Low &&
    DashboardUsage.WeeklyLevel(11, false) == WeeklyUsageLevel.Low &&
    DashboardUsage.WeeklyLevel(10, false) == WeeklyUsageLevel.Critical &&
    DashboardUsage.WeeklyLevel(1, false) == WeeklyUsageLevel.Critical &&
    DashboardUsage.WeeklyLevel(0, false) == WeeklyUsageLevel.Depleted &&
    DashboardUsage.WeeklyLevel(0, true) == WeeklyUsageLevel.Normal &&
    DashboardUsage.WeeklyLevel(null, false) == WeeklyUsageLevel.Normal,
    "Weekly warning thresholds should follow remaining allowance and fresh data");
Check(DashboardUsage.DayLabel(utcNow) == "sun" && DashboardUsage.DayLabel(utcNow.AddDays(-3)) == "thur",
    "Reset day labels did not match macOS");
Check(DashboardUsage.Clock(utcNow, uses24Hours: false) == "6:00 pm" &&
    DashboardUsage.Clock(utcNow, uses24Hours: true) == "18:00", "Clock format did not honor the selected preference");
var weeklyReset = utcNow.AddDays(4);
Check(DashboardUsage.ProjectedExhaustion(49, weeklyReset, utcNow, TimeSpan.FromDays(7)) is { } projection &&
    projection > utcNow && projection < weeklyReset, "Missing projected exhaustion for fast usage");
Check(DashboardUsage.ProjectedExhaustion(80, weeklyReset, utcNow, TimeSpan.FromDays(7)) is null &&
    DashboardUsage.ProjectedExhaustion(0, weeklyReset, utcNow, TimeSpan.FromDays(7)) is null,
    "Projection appeared for slow or exhausted usage");
Check(DashboardUsage.SegmentCounts([new(.99, 1), new(.01, .65)], 42, distribution: true).SequenceEqual([41, 1]) &&
    DashboardUsage.SegmentCounts([new(.98, 1), new(.01, .65), new(.01, .48)], 2, distribution: true).SequenceEqual([1, 1, 0]),
    "Model distribution lost a small share or exceeded the available segments");
Check(DashboardUsage.SegmentCounts([new(.49, 1)], 40, distribution: false).SequenceEqual([20]),
    "Weekly progress did not retain an unfilled track");
var log = new LocalCodexActivity.SessionLog();
var logDay = DateOnly.FromDateTime(utcNow.UtcDateTime);
foreach (var line in """
    {"timestamp":"2026-12-06T17:00:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}
    {"timestamp":"2026-12-06T17:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100},"last_token_usage":{"total_tokens":100,"input_tokens":75,"cached_input_tokens":15,"output_tokens":25}}}}
    {"timestamp":"2026-12-06T17:02:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100},"last_token_usage":{"total_tokens":100}}}}
    {"timestamp":"2026-12-06T17:03:00Z","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}
    {"timestamp":"2026-12-06T17:04:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":101},"last_token_usage":{"total_tokens":1,"input_tokens":1,"cached_input_tokens":0,"output_tokens":0}}}}
    {"timestamp":"2026-12-06T17:05:00Z","type":"turn_context","payload":{"model":"gpt-6-sol"}}
    {"timestamp":"2026-12-06T17:06:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":221},"last_token_usage":{"total_tokens":120,"input_tokens":100,"cached_input_tokens":50,"output_tokens":20}}}}
    {"timestamp":"2026-12-06T17:07:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":310221},"last_token_usage":{"total_tokens":310000,"input_tokens":300000,"cached_input_tokens":200000,"output_tokens":10000}}}}
    {"timestamp":"2026-12-07T17:04:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":310320},"last_token_usage":{"total_tokens":99}}}}
    """.Split('\n'))
    log.Ingest(System.Text.Encoding.UTF8.GetBytes(line), logDay, utcNow, TimeZoneInfo.Utc);
var activity = log.Days[logDay];
Check(activity.Requests == 4 && activity.NewestModel == "gpt-6-sol" &&
    activity.Models.Select(model => model.Tokens).SequenceEqual([310120L, 100L, 1L]),
    "Local activity did not group models or drop duplicate and future events");
Check(activity.EstimatedCost is { } cost && Math.Abs(cost - .6306835) < .0000001,
    "The mixed-model estimate did not use GPT-6 Sol's short and long context cache rates");
foreach (var line in """
    {"timestamp":"2026-12-06T17:08:00Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
    {"timestamp":"2026-12-06T17:09:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":310341},"last_token_usage":{"total_tokens":120,"input_tokens":100,"cached_input_tokens":50,"output_tokens":20}}}}
    {"timestamp":"2026-12-06T17:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":620341},"last_token_usage":{"total_tokens":310000,"input_tokens":300000,"cached_input_tokens":200000,"output_tokens":10000}}}}
    """.Split('\n'))
    log.Ingest(System.Text.Encoding.UTF8.GetBytes(line), logDay, utcNow, TimeZoneInfo.Utc);
Check(log.Days[logDay] is { Requests: 6, EstimatedCost: { } astraCost } &&
    Math.Abs(astraCost - (.6306835 + .00122 + 2.36)) < .0000001,
    "The mixed-model estimate did not use GPT-6.3 Astra's short and long context rates");
foreach (var line in """
    {"timestamp":"2026-12-06T17:11:00Z","type":"turn_context","payload":{"model":"gpt-5.6-terra"}}
    {"timestamp":"2026-12-06T17:12:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":620461},"last_token_usage":{"total_tokens":120,"input_tokens":100,"cached_input_tokens":50,"output_tokens":20}}}}
    {"timestamp":"2026-12-06T17:13:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":930461},"last_token_usage":{"total_tokens":310000,"input_tokens":300000,"cached_input_tokens":200000,"output_tokens":10000}}}}
    """.Split('\n'))
    log.Ingest(System.Text.Encoding.UTF8.GetBytes(line), logDay, utcNow, TimeZoneInfo.Utc);
Check(log.Days[logDay] is { Requests: 8, EstimatedCost: { } terraCost } &&
    Math.Abs(terraCost - (.6306835 + .00122 + 2.36 + .00035 + .66)) < .0000001,
    "The mixed-model estimate did not use GPT-5.6 Terra's short and long context rates");
var completeCost = log.Days[logDay].EstimatedCost;
Check(!log.Days[logDay].IsCostPartial, "Priced activity should have a complete estimate");
var unpricedLog = new LocalCodexActivity.SessionLog();
foreach (var line in """
    {"timestamp":"2026-12-06T17:14:00Z","type":"turn_context","payload":{"model":"unpriced-model"}}
    {"timestamp":"2026-12-06T17:15:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120},"last_token_usage":{"total_tokens":120,"input_tokens":100,"cached_input_tokens":50,"output_tokens":20}}}}
    """.Split('\n'))
    unpricedLog.Ingest(System.Text.Encoding.UTF8.GetBytes(line), logDay, utcNow, TimeZoneInfo.Utc);
var unpriced = unpricedLog.Days[logDay];
Check(unpriced.EstimatedCost is null, "Unpriced activity should not display a zero-dollar estimate");
unpriced.Merge(log.Days[logDay]);
Check(unpriced.Requests == 9 && unpriced.EstimatedCost == completeCost && unpriced.IsCostPartial,
    "An unpriced session should mark the estimate partial while preserving the priced subtotal");

(string Model, double Cost)[] pricedModels = [
    ("gpt-6.3-astra", 1.22), ("gpt-6.2-astra", 1.22), ("gpt-6-astra", 1.55),
    ("gpt-6.2-sol", .305), ("gpt-6.1-sol", .305), ("gpt-6-sol", .31),
    ("gpt-6.1-terra", .1525), ("gpt-6-luna", .0155),
    ("gpt-5.6-sol", .875), ("gpt-5.6", .875), ("gpt-5.6-terra", .35),
    ("gpt-5.6-luna", .035), ("gpt-5.5", .875), ("gpt-5.5-2026-04-23", .875),
    ("gpt-5.4", .4375), ("gpt-5.4-2026-03-05", .4375),
    ("gpt-5.4-mini", .13125), ("gpt-5.4-mini-2026-03-17", .13125), ("gpt-5.3-codex", .37625)
];
foreach (var (model, expectedCost) in pricedModels)
{
    var modelLog = new LocalCodexActivity.SessionLog();
    var contextLine = $$$"""{"timestamp":"2026-12-06T17:00:00Z","type":"turn_context","payload":{"model":"{{{model}}}"}}""";
    const string tokenLine = """{"timestamp":"2026-12-06T17:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120000},"last_token_usage":{"total_tokens":120000,"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":20000}}}}""";
    foreach (var line in new[] { contextLine, tokenLine })
        modelLog.Ingest(System.Text.Encoding.UTF8.GetBytes(line), logDay, utcNow, TimeZoneInfo.Utc);
    Check(modelLog.Days[logDay] is { EstimatedCost: { } estimate, IsCostPartial: false } &&
        Math.Abs(estimate - expectedCost) < .0000001, $"Missing or incorrect Standard rate for {model}");
}

var historyNow = new DateTimeOffset(2026, 12, 11, 18, 0, 0, TimeSpan.Zero);
var eastern = TimeZoneInfo.FindSystemTimeZoneById("America/New_York");
var localHistoryHome = Path.Combine(Path.GetTempPath(), "ChatGPTUsage-local-test-" + Guid.NewGuid().ToString("N"));
try
{
    var activeDirectory = Directory.CreateDirectory(Path.Combine(localHistoryHome, "sessions", "2026", "11", "20"));
    var archive = Directory.CreateDirectory(Path.Combine(localHistoryHome, "archived_sessions"));
    var rolloutName = $"rollout-2026-11-20T12-00-00-{Guid.NewGuid():D}.jsonl";
    var active = Path.Combine(activeDirectory.FullName, rolloutName);
    var duplicate = Path.Combine(archive.FullName, rolloutName);
    var archived = Path.Combine(archive.FullName, $"rollout-2026-11-19T12-00-00-{Guid.NewGuid():D}.jsonl");
    const string context = """{"timestamp":"2026-12-09T23:59:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}""";
    static string Tokens(string timestamp, long total, long last) => System.Text.Json.JsonSerializer.Serialize(new
    {
        timestamp,
        type = "event_msg",
        payload = new
        {
            type = "token_count",
            info = new { total_token_usage = new { total_tokens = total }, last_token_usage = new { total_tokens = last } },
        },
    });
    // Thursday in UTC is still Wednesday in New York at this event's timestamp.
    var wed = Tokens("2026-12-10T01:00:00Z", 100, 100);
    var thu = Tokens("2026-12-10T12:00:00Z", 170, 70);
    var fri = Tokens("2026-12-11T12:00:00Z", 210, 40);
    var contents = string.Join('\n', context, wed, thu, fri);
    File.WriteAllText(active, contents);
    File.WriteAllText(duplicate, contents);
    File.WriteAllText(archived, Tokens("2026-12-10T16:00:00Z", 20, 20) + "\n");
    foreach (var file in new[] { active, duplicate, archived }) File.SetLastWriteTimeUtc(file, historyNow.UtcDateTime);

    var index = new LocalCodexLogIndex();
    var initial = index.Read(localHistoryHome, historyNow, eastern);
    Check(initial is { IsPartial: false } && initial.Days.Select(day => day.Tokens).SequenceEqual(new long?[] { 0, 0, 0, 0, 100, 90, 0 }),
        "Local history missed older sessions, double-counted a duplicate, put an event on the wrong date, or read an incomplete line");
    File.AppendAllText(active, "\n" + fri + "\n");
    var updated = index.Read(localHistoryHome, historyNow, eastern);
    Check(updated?.Today is { Requests: 1, Tokens: 40 } today && today.Models.SequenceEqual([new("gpt-6.2-sol", 40)]) &&
        updated.Days.Select(day => day.Tokens).SequenceEqual(new long?[] { 0, 0, 0, 0, 100, 90, 40 }),
        "Incremental history did not resume the last record, retain its model, or exclude the repeated total");
    var cachePath = Path.Combine(localHistoryHome, "cache");
    var usageCache = new UsageCache(cachePath);
    usageCache.Write(updated!, "activity", "test-source", DateTimeOffset.UtcNow);
    var restored = new UsageCache(cachePath).Read<LocalCodexHistory>("activity", "test-source")?.Value;
    Check(restored is not null && restored.CanRestore() && restored.Today?.Tokens == 40 && restored.Days.SequenceEqual(updated!.Days) &&
        restored.Today.Models.SequenceEqual(updated.Today!.Models), "Cached dashboard did not survive reopening");
    var malformed = restored! with { Today = restored.Today! with { Models = [null!] } };
    usageCache.Write(malformed, "activity", "test-source", DateTimeOffset.UtcNow);
    Check(usageCache.Read<LocalCodexHistory>("activity", "test-source") is { } invalid && !invalid.Value.CanRestore(),
        "Dashboard restored a null model entry");
    Check(DashboardUsage.LocalResetTime(long.MaxValue) is null &&
        DashboardUsage.LocalResetTime(0)?.ToUnixTimeSeconds() == 0,
        "Invalid cached reset time was accepted or a valid timestamp was dropped");
    Check(usageCache.Read<LocalCodexHistory>("activity", "other-source") is null,
        "Cached dashboard crossed data sources");
    File.WriteAllText(Path.Combine(cachePath, "activity-v1.json"), "{");
    Check(usageCache.Read<LocalCodexHistory>("activity", "test-source") is null,
        "Malformed dashboard cache was accepted");
}
finally { Directory.Delete(localHistoryHome, recursive: true); }

var accountDay = new DateOnly(2026, 3, 8);
var accountDays = DashboardUsage.AccountTokenDays([
    new("2026-03-08", 2400), new("2026-03-02", 1500), new("2026-03-03", 0),
    new("2026-03-05", null), new("2026-03-06", -1), new("2026-03-09", 500), null
], accountDay);
Check(accountDays is not null &&
    accountDays.Select(day => day.Date.Day).SequenceEqual([2, 3, 4, 5, 6, 7, 8]) &&
    accountDays.Select(day => day.Tokens).SequenceEqual(new long?[] { 1500, 0, null, null, null, null, 2400 }),
    "Account history should preserve missing dates, zero counts, and the displayed date window");
Check(DashboardUsage.AccountTokenDays(null, accountDay) is null &&
    DashboardUsage.AccountTokenDays([], accountDay) is null &&
    DashboardUsage.AccountTokenDays([new("2026-02-28", 25)], accountDay) is null,
    "Unavailable account history should allow the local dashboard to supply token counts");
var accountJsonOptions = new JsonSerializerOptions { PropertyNameCaseInsensitive = true };
foreach (var invalidBuckets in new[] { "{}", """[{"startDate":"2026-03-08","tokens":"invalid"}]""" })
{
    var response = JsonSerializer.Deserialize<AccountUsageResponse>(
        $$"""{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":{{invalidBuckets}}}""", accountJsonOptions);
    Check(response is { Summary.LifetimeTokens: 10000, DailyUsageBuckets: null },
        "Invalid daily history must preserve lifetime statistics");
}
var accountResponse = JsonSerializer.Deserialize<AccountUsageResponse>(
    """{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":[{"startDate":"2026-03-08","tokens":2400}]}""", accountJsonOptions);
var cachedAccountResponse = JsonSerializer.Deserialize<AccountUsageResponse>(
    JsonSerializer.Serialize(accountResponse, accountJsonOptions), accountJsonOptions);
Check(DashboardUsage.AccountTokenDays(cachedAccountResponse?.DailyUsageBuckets, accountDay)?.Last().Tokens == 2400,
    "Valid account history should survive the cache round trip");
var accountSummary = JsonSerializer.Deserialize<AccountTokenUsageSummary>(
    """{"lifetimeTokens":144000000000,"currentStreakDays":1,"peakDailyTokens":2410000000,"longestStreakDays":80,"longestRunningTurnSec":8400}""",
    accountJsonOptions);
Check(DashboardUsage.AccountMetrics(accountSummary).SequenceEqual([
        new("lifetime", "144B"), new("current streak", "1 day"), new("peak day", DashboardUsage.TokenCount(2_410_000_000)),
        new("longest streak", "80 days"), new("longest turn", "2h 20m")
    ]),
    "Account summary should display all reported lifetime statistics");
Check(DashboardUsage.AccountMetrics(new() { LifetimeTokens = -1, CurrentStreakDays = 0, LongestRunningTurnSec = 43 })
    .SequenceEqual([new("current streak", "0 days"), new("longest turn", "43s")]),
    "Account summary should omit unavailable stats while preserving zero and subminute values");
Console.WriteLine($"PASS: {checks - dashboardChecks} dashboard checks");

// Optional network integration check against the repository's actual public assets.
if (args.Contains("--download-latest"))
{
    var update = await UpdateCheckService.FetchAvailableUpdateAsync(new Version(0, 0, 0));
    var package = update?.Package ?? throw new Exception("Latest release has no verified update package");
    var temporary = Path.Combine(Path.GetTempPath(), "ChatGPTUsage-update-test-" + Guid.NewGuid().ToString("N"));
    Directory.CreateDirectory(temporary);
    try
    {
        await UpdateInstaller.DownloadAsync(package.Installer, temporary);
        var file = await UpdateInstaller.DownloadAsync(package.Checksum, temporary);
        UpdateInstaller.VerifyChecksumFile(await File.ReadAllTextAsync(file), package.Installer);
        Console.WriteLine($"PASS: public Windows v{update!.Version} download, redirects, size and SHA256");
    }
    finally { Directory.Delete(temporary, recursive: true); }
}
