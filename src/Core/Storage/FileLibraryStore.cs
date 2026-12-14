using System.Text.Encodings.Web;
using System.Text.Json;
using Core.Abstractions;
using Core.Domain;
using Core.Dto;

namespace Core.Storage;

public sealed class FileLibraryStore(string path) : ILibraryStore
{
    private static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    private readonly Dictionary<string, BookCopy> _cache = new(StringComparer.OrdinalIgnoreCase);
    private readonly string _path = Path.GetFullPath(path);
    private bool _loaded;

    private void EnsureLoaded()
    {
        if (_loaded) return;

        if (File.Exists(_path))
        {
            var dtos = DeserializeDtos(File.ReadAllText(_path), _path);
            _cache.Clear();
            for (var i = 0; i < dtos.Count; i++)
            {
                try
                {
                    var copy = BookCopy.FromDto(dtos[i]);
                    _cache[copy.Id] = copy;
                }
                catch (Exception ex) when (ex is ArgumentException or DomainException)
                {
                    throw new DomainException($"Запис {i + 1} у {Path.GetFileName(_path)}: {ex.Message}", ex);
                }
            }
        }

        _loaded = true;
    }

    private void Flush()
    {
        WriteAtomic(_path, _cache.Values.Select(c => c.ToDto()).ToList());
    }

    public void ExportToFile(string targetPath)
    {
        if (string.IsNullOrWhiteSpace(targetPath))
            throw new ArgumentException("Шлях до файлу експорту не може бути порожнім.", nameof(targetPath));

        EnsureLoaded();
        WriteAtomic(Path.GetFullPath(targetPath), _cache.Values.Select(c => c.ToDto()).ToList());
    }

    public int ImportFromFile(string sourcePath, bool overwriteExisting = false)
    {
        if (string.IsNullOrWhiteSpace(sourcePath))
            throw new ArgumentException("Шлях до файлу імпорту не може бути порожнім.", nameof(sourcePath));

        var fullSource = Path.GetFullPath(sourcePath);
        if (!File.Exists(fullSource))
            throw new FileNotFoundException($"Файл імпорту не знайдено: {fullSource}", fullSource);

        var dtos = DeserializeDtos(File.ReadAllText(fullSource), fullSource);
        EnsureLoaded();

        var imported = 0;
        for (var i = 0; i < dtos.Count; i++)
        {
            BookCopy copy;
            try
            {
                copy = BookCopy.FromDto(dtos[i]);
            }
            catch (Exception ex) when (ex is ArgumentException or DomainException)
            {
                throw new DomainException($"Запис {i + 1}: {ex.Message}", ex);
            }

            if (!overwriteExisting && _cache.ContainsKey(copy.Id))
                continue;

            _cache[copy.Id] = copy;
            imported++;
        }

        Flush();
        return imported;
    }

    private static List<BookCopyDto> DeserializeDtos(string json, string sourceName)
    {
        if (string.IsNullOrWhiteSpace(json))
            return [];

        try
        {
            return JsonSerializer.Deserialize<List<BookCopyDto>>(json, Options)
                ?? throw new DomainException($"Файл {Path.GetFileName(sourceName)} не містить масиву JSON.");
        }
        catch (JsonException ex)
        {
            throw new DomainException($"Некоректний JSON у файлі {Path.GetFileName(sourceName)}: {ex.Message}", ex);
        }
    }

    private static void WriteAtomic(string destinationPath, List<BookCopyDto> dtos)
    {
        var dir = Path.GetDirectoryName(destinationPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);

        var tmp = $"{destinationPath}.{Guid.NewGuid():N}.tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(dtos, Options));
        File.Move(tmp, destinationPath, overwrite: true);
    }

    public IReadOnlyList<BookCopy> List()
    {
        EnsureLoaded();
        return _cache.Values.ToList();
    }

    public BookCopy? GetById(string id)
    {
        EnsureLoaded();
        return string.IsNullOrWhiteSpace(id) ? null : _cache.GetValueOrDefault(id.Trim());
    }

    public void Add(BookCopy item)
    {
        ArgumentNullException.ThrowIfNull(item);
        EnsureLoaded();
        if (_cache.ContainsKey(item.Id))
            throw new DomainException($"Запис з id={item.Id} уже існує.");
        _cache.Add(item.Id, item);
        Flush();
    }

    public void Update(BookCopy item)
    {
        ArgumentNullException.ThrowIfNull(item);
        EnsureLoaded();
        _cache[item.Id] = item;
        Flush();
    }

    public bool Remove(string id)
    {
        EnsureLoaded();
        if (string.IsNullOrWhiteSpace(id)) return false;
        if (!_cache.Remove(id.Trim())) return false;
        Flush();
        return true;
    }
}
