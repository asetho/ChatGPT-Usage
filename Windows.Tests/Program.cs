using ChatGPTUsage.Windows;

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
var utcNow = new DateTimeOffset(2026, 12, 6, 18, 0, 0, TimeSpan.Zero);
Check(DashboardUsage.Remaining(int.MinValue) == 100 && DashboardUsage.Remaining(80) == 20,
    "Weekly usage did not clamp and convert to remaining");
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
var activity = new LocalCodexActivity();
activity.Ingest(new StringReader("""
    {"timestamp":"2026-12-06T17:00:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}
    {"timestamp":"2026-12-06T17:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100},"last_token_usage":{"total_tokens":100,"input_tokens":75,"cached_input_tokens":15,"output_tokens":25}}}}
    {"timestamp":"2026-12-06T17:02:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100},"last_token_usage":{"total_tokens":100}}}}
    {"timestamp":"2026-12-06T17:03:00Z","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}
    {"timestamp":"2026-12-06T17:04:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":101},"last_token_usage":{"total_tokens":1,"input_tokens":1,"cached_input_tokens":0,"output_tokens":0}}}}
    {"timestamp":"2026-12-07T17:04:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":200},"last_token_usage":{"total_tokens":99}}}}
    """), utcNow.AddHours(-18), utcNow);
Check(activity.Requests == 2 && activity.NewestModel == "gpt-6.1-sol" &&
    activity.Models.Select(model => model.Tokens).SequenceEqual([100L, 1L]) && activity.EstimatedCost is > 0,
    "Local activity did not group models, drop duplicate and future events, or preserve the cost estimate");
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
