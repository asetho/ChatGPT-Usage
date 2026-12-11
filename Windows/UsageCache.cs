using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ChatGPTUsage.Windows;

internal sealed class UsageCache(string directory)
{
    internal static UsageCache Local { get; } = new(Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "asetho", "ChatGPT Usage", "Cache"));

    private const int Limit = 512 * 1024;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        IgnoreReadOnlyProperties = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    internal sealed record Entry<T>(string Source, DateTimeOffset SavedAt, T Value);

    private string FilePath(string name) => Path.Combine(directory, name + "-v1.json");

    internal Entry<T>? Read<T>(string name, string source)
    {
        try
        {
            using var stream = new FileStream(FilePath(name), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            if (stream.Length > Limit) return null;
            var bytes = new byte[(int)stream.Length];
            stream.ReadExactly(bytes);
            var entry = JsonSerializer.Deserialize<Entry<T>>(bytes, JsonOptions);
            return entry is not null && entry.Value is not null && entry.SavedAt <= DateTimeOffset.Now
                && string.Equals(entry.Source, source, StringComparison.OrdinalIgnoreCase) ? entry : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return null;
        }
    }

    internal void Write<T>(T value, string name, string source, DateTimeOffset savedAt)
    {
        var temporary = FilePath(name) + "." + Guid.NewGuid().ToString("N");
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new Entry<T>(source, savedAt, value), JsonOptions);
            if (bytes.Length > Limit) return;
            Directory.CreateDirectory(directory);
            File.WriteAllBytes(temporary, bytes);
            File.Move(temporary, FilePath(name), overwrite: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            Delete(temporary);
        }
    }

    internal void Clear(string name) => Delete(FilePath(name));

    private static void Delete(string path)
    {
        try { File.Delete(path); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
