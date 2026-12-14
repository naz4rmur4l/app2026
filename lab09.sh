#!/usr/bin/env bash
set -euo pipefail

mkdir -p src/Core/Configuration src/Core/Storage src/Cli tests/Core.Tests

cat > src/Core/Configuration/AppOptions.cs <<'EOF'
namespace Core.Configuration;

public sealed class AppOptions
{
    public string EnvironmentName { get; init; } = "Development";
    public LoggingOptions Logging { get; init; } = new();
    public StorageOptions Storage { get; init; } = new();
    public LibraryOptions Library { get; init; } = new();
}

public sealed class LoggingOptions
{
    public string MinimumLevel { get; init; } = "Information";
}

public sealed class StorageOptions
{
    public string DataPath { get; init; } = "data";
    public string FileName { get; init; } = "catalog.json";

    public string ResolveFullPath(string baseDir)
    {
        var root = Path.IsPathRooted(DataPath)
            ? DataPath
            : Path.Combine(baseDir, DataPath);
        Directory.CreateDirectory(root);
        return Path.GetFullPath(Path.Combine(root, FileName));
    }
}

public sealed class LibraryOptions
{
    public int LoanDays { get; init; } = 14;
}
EOF

cat > src/Core/Storage/FileLibraryStore.cs <<'EOF'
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
EOF

cat > src/Cli/appsettings.json <<'EOF'
{
  "EnvironmentName": "Production",
  "Logging": {
    "MinimumLevel": "Warning"
  },
  "Storage": {
    "DataPath": "data",
    "FileName": "catalog.json"
  },
  "Library": {
    "LoanDays": 14
  }
}
EOF

cat > src/Cli/appsettings.Development.json <<'EOF'
{
  "EnvironmentName": "Development",
  "Logging": {
    "MinimumLevel": "Information"
  },
  "Storage": {
    "DataPath": "data",
    "FileName": "catalog.json"
  },
  "Library": {
    "LoanDays": 14
  }
}
EOF

cat > src/Cli/Cli.csproj <<'EOF'
<Project Sdk="Microsoft.NET.Sdk">

  <ItemGroup>
    <ProjectReference Include="..\Core\Core.csproj" />
  </ItemGroup>

  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
  </PropertyGroup>

  <ItemGroup>
    <PackageReference Include="Microsoft.Extensions.Configuration" Version="10.*" />
    <PackageReference Include="Microsoft.Extensions.Configuration.Binder" Version="10.*" />
    <PackageReference Include="Microsoft.Extensions.Configuration.CommandLine" Version="10.*" />
    <PackageReference Include="Microsoft.Extensions.Configuration.EnvironmentVariables" Version="10.*" />
    <PackageReference Include="Microsoft.Extensions.Configuration.Json" Version="10.*" />
    <PackageReference Include="Microsoft.Extensions.Configuration.UserSecrets" Version="10.*" />
  </ItemGroup>

  <ItemGroup>
    <None Update="appsettings.json">
      <CopyToOutputDirectory>PreserveNewest</CopyToOutputDirectory>
      <CopyToPublishDirectory>PreserveNewest</CopyToPublishDirectory>
    </None>
    <None Update="appsettings.*.json">
      <CopyToOutputDirectory>PreserveNewest</CopyToOutputDirectory>
      <CopyToPublishDirectory>PreserveNewest</CopyToPublishDirectory>
    </None>
  </ItemGroup>

</Project>
EOF

cat > src/Cli/Program.cs <<'EOF'
using System.Reflection;
using System.Text;
using Core;
using Core.Abstractions;
using Core.Configuration;
using Core.Domain;
using Core.Events;
using Core.Services;
using Core.Storage;
using Microsoft.Extensions.Configuration;

Console.OutputEncoding = Encoding.UTF8;

string? command = args.FirstOrDefault(a => !a.StartsWith("--"));

if (command is not null && !command.StartsWith("report-") && command != "import-json" && command != "export" && command != "import")
    return Demos.RunImport(command);
if (args.Contains("--domain"))
    return Demos.RunDomain();

var envName = Environment.GetEnvironmentVariable("CROSSAPP_ENVIRONMENT") ?? "Development";

var config = new ConfigurationBuilder()
    .SetBasePath(AppContext.BaseDirectory)
    .AddJsonFile("appsettings.json", optional: false, reloadOnChange: false)
    .AddJsonFile($"appsettings.{envName}.json", optional: true, reloadOnChange: false)
    .AddUserSecrets(Assembly.GetExecutingAssembly(), optional: true)
    .AddEnvironmentVariables(prefix: "CROSSAPP_")
    .AddCommandLine(args)
    .Build();

var options = config.Get<AppOptions>() ?? new AppOptions();
var legacyDataPath = Environment.GetEnvironmentVariable("CROSSAPP_DATA_PATH");

var storageOptions = new StorageOptions
{
    DataPath = string.IsNullOrWhiteSpace(legacyDataPath) ? options.Storage.DataPath : legacyDataPath,
    FileName = options.Storage.FileName
};

var resolvedFilePath = storageOptions.ResolveFullPath(AppContext.BaseDirectory);
var apiKey = config["Integration:ApiKey"];

Console.WriteLine($"Середовище: {envName} (профіль опцій: {options.EnvironmentName}, лог: {options.Logging.MinimumLevel})");
Console.WriteLine($"Файл даних: {resolvedFilePath}");
Console.WriteLine(apiKey is null
    ? "ApiKey: не заданий"
    : $"ApiKey: присутній, довжина {apiKey.Length}");

bool useFile = args.Contains("--file") || command is "export" or "import";
ILibraryStore store = useFile
    ? new FileLibraryStore(resolvedFilePath)
    : new InMemoryLibraryStore(SampleData.Copies());
var service = new LendingService(store);

if (command == "export")
{
    try
    {
        if (store is not FileLibraryStore fileStore)
        {
            var tempFileStore = new FileLibraryStore(resolvedFilePath);
            foreach (var copy in SampleData.Copies())
            {
                if (tempFileStore.GetById(copy.Id) is null)
                    tempFileStore.Add(copy);
            }
            fileStore = tempFileStore;
        }

        var targetArg = args.SkipWhile(a => a != "export").Skip(1).FirstOrDefault(a => !a.StartsWith("--"));
        var exportTarget = targetArg is null
            ? resolvedFilePath
            : Path.IsPathRooted(targetArg)
                ? targetArg
                : Path.Combine(Environment.CurrentDirectory, targetArg);

        fileStore.ExportToFile(exportTarget);
        var count = fileStore.List().Count;
        Console.WriteLine($"Експортовано {count} записів у {Path.GetFullPath(exportTarget)}.");
        return 0;
    }
    catch (DomainException ex)
    {
        Console.WriteLine($"Дані відхилено: {ex.Message}");
        return 1;
    }
    catch (IOException ex)
    {
        Console.WriteLine($"Помилка файлу під час експорту: {ex.Message}");
        return 1;
    }
}

if (command == "import")
{
    var sourceArg = args.SkipWhile(a => a != "import").Skip(1).FirstOrDefault(a => !a.StartsWith("--"));
    var importSource = sourceArg is null
        ? resolvedFilePath
        : Path.IsPathRooted(sourceArg)
            ? sourceArg
            : Path.Combine(Environment.CurrentDirectory, sourceArg);

    try
    {
        var fileStore = new FileLibraryStore(resolvedFilePath);
        var imported = fileStore.ImportFromFile(importSource);
        Console.WriteLine($"Імпортовано {imported} записів із {Path.GetFullPath(importSource)}.");
        return 0;
    }
    catch (FileNotFoundException)
    {
        Console.WriteLine($"Файл не знайдено: {importSource}");
        return 1;
    }
    catch (DomainException ex)
    {
        Console.WriteLine($"Дані відхилено: {ex.Message}");
        return 1;
    }
    catch (IOException ex)
    {
        Console.WriteLine($"Помилка файлу під час імпорту: {ex.Message}");
        return 1;
    }
}

if (command == "import-json")
{
    string importPath = args.SkipWhile(a => a != "import-json").Skip(1).FirstOrDefault(a => !a.StartsWith("--"))
        ?? resolvedFilePath;

    using var cts = new CancellationTokenSource();
    Console.CancelKeyPress += (_, e) =>
    {
        e.Cancel = true;
        cts.Cancel();
    };

    if (args.Contains("--timeout"))
        cts.CancelAfter(TimeSpan.FromSeconds(2));

    try
    {
        var added = await service.ImportAsync(new JsonBookCopyImporter(), importPath, cts.Token);
        Console.WriteLine($"Імпортовано записів: {added}");
        return 0;
    }
    catch (OperationCanceledException)
    {
        Console.WriteLine("Імпорт скасовано.");
        return 130;
    }
    catch (DomainException ex)
    {
        Console.WriteLine($"Дані відхилено: {ex.Message}");
        return 1;
    }
    catch (FileNotFoundException)
    {
        Console.WriteLine($"Файл не знайдено: {importPath}");
        return 1;
    }
}

if (command is not null)
    return ReportCommands.Run(command, service);

Console.WriteLine($"Записів на старті: {service.All().Count}");

var logPath = Path.Combine(AppContext.BaseDirectory, "logs", "app.log");
var logDir = Path.GetDirectoryName(logPath);
if (!string.IsNullOrEmpty(logDir))
    Directory.CreateDirectory(logDir);

void OnLibraryChanged(object? sender, LibraryChangedEventArgs e)
{
    string details = e.Kind == LibraryChangeKind.CopyIssued
        ? $"видано читачу {e.ReaderId} до дати {e.DueDate:yyyy-MM-dd}"
        : "";
    var line = $"{e.At:HH:mm:ss} {e.Kind,-12} {e.CopyId} {details}".TrimEnd();
    Console.WriteLine(line);
    File.AppendAllText(logPath, line + Environment.NewLine);
}
service.Changed += OnLibraryChanged;

int changes = 0;
service.Changed += (_, _) => changes++;

DateOnly today = DateOnly.FromDateTime(DateTime.Today);

Console.WriteLine();
Console.WriteLine("=== Сценарій 1: додати, видати, показати, знайти, повернути ===");

BookCopy created = service.AddCopy("978-966-00-0001-4");
Console.WriteLine($"Додано: {created}");

Loan loan = service.IssueCopy(created.Id, "R-100", today);
Console.WriteLine($"Видано: {loan}");

Console.WriteLine("Список:");
foreach (BookCopy c in service.All())
    Console.WriteLine($"  {c.Id,-9} {c.Isbn,-18} {(c.IsIssued ? "видано" : "у фонді")}");

BookCopy? found = service.Find(created.Id.ToUpperInvariant());
Console.WriteLine($"Знайдено за id {created.Id.ToUpperInvariant()}: {found?.ToString() ?? "(немає)"}");

service.ReturnCopy(created.Id);
Console.WriteLine($"Повернено: {service.Find(created.Id)}");
Console.WriteLine($"Подій отримано: {changes}");

Console.WriteLine();
Console.WriteLine("=== Сценарій 2: відмови (виняток є, рядка події немає) ===");
Try("повернути вдруге", () => service.ReturnCopy(created.Id));
Try("видати неіснуючий id", () => service.IssueCopy("no-such-id", "R-101", today));
Try("видати вже виданий примірник", () =>
{
    service.IssueCopy(created.Id, "R-102", today);
    service.IssueCopy(created.Id, "R-103", today);
});
Try("додати дубль id у сховище",
    () => store.Add(BookCopy.Create(created.Id.ToUpperInvariant(), "978-966-00-0002-1")));
Console.WriteLine($"Подій отримано: {changes}");

Console.WriteLine();
Console.WriteLine("=== Сценарій 3: відписка ===");
service.Changed -= OnLibraryChanged;
service.ReturnCopy(created.Id);
Console.WriteLine($"Подій отримано: {changes}");

Console.WriteLine();
Console.WriteLine("=== Сценарій 4: Func замість події ===");
var issued = service.FindAll(c => c.IsIssued);
Console.WriteLine($"FindAll(c => c.IsIssued): {issued.Count}");
foreach (BookCopy c in issued)
    Console.WriteLine($"  {c.Id} {c.Isbn}");

Console.WriteLine();
Console.WriteLine($"Записів наприкінці: {service.All().Count}");
Console.WriteLine($"Лог подій: {logPath}");
Console.WriteLine($"Звіти (лаб. 7): dotnet run --project src/Cli -- {ReportCommands.Usage}");
Console.WriteLine("Експорт / імпорт JSON (лаб. 9): dotnet run --project src/Cli -- export | import [файл.json]");
return 0;

static void Try(string title, Action action)
{
    try
    {
        action();
        Console.WriteLine($"  {title}: виняток НЕ спрацював!");
    }
    catch (Exception ex)
    {
        Console.WriteLine($"  {title}: помилка — {ex.Message}");
    }
}
EOF

cat > tests/Core.Tests/ConfigurationAndFileStoreTests.cs <<'EOF'
using Core;
using Core.Configuration;
using Core.Domain;
using Core.Storage;
using Xunit;

namespace Core.Tests;

public sealed class ConfigurationAndFileStoreTests
{
    [Fact]
    public void StorageOptions_ResolveFullPath_UsesBaseDirForRelativePath()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"crossapp_cfg_{Guid.NewGuid():N}");
        try
        {
            var options = new StorageOptions { DataPath = "custom-data", FileName = "books.json" };
            var resolved = options.ResolveFullPath(tempRoot);

            Assert.Equal(Path.GetFullPath(Path.Combine(tempRoot, "custom-data", "books.json")), resolved);
            Assert.True(Directory.Exists(Path.Combine(tempRoot, "custom-data")));
        }
        finally
        {
            if (Directory.Exists(tempRoot))
                Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Fact]
    public void FileLibraryStore_ExportAndImport_PreservesCyrillicAndAtomicWrite()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"crossapp_store_{Guid.NewGuid():N}");
        var storePath = Path.Combine(tempDir, "catalog.json");
        var exportPath = Path.Combine(tempDir, "export.json");

        try
        {
            var store = new FileLibraryStore(storePath);
            var copy = BookCopy.Create("B-101", "978-966-00-0010-6");
            store.Add(copy);
            store.ExportToFile(exportPath);

            Assert.True(File.Exists(exportPath));
            var json = File.ReadAllText(exportPath);
            Assert.DoesNotContain("\\u04", json);
            Assert.Empty(Directory.GetFiles(tempDir, "*.tmp"));

            var targetStore = new FileLibraryStore(Path.Combine(tempDir, "imported.json"));
            var importedCount = targetStore.ImportFromFile(exportPath);

            Assert.Equal(1, importedCount);
            Assert.NotNull(targetStore.GetById("B-101"));
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public void FileLibraryStore_CorruptJson_ThrowsDomainException()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"crossapp_badjson_{Guid.NewGuid():N}");
        var badFile = Path.Combine(tempDir, "broken.json");
        Directory.CreateDirectory(tempDir);
        File.WriteAllText(badFile, "{ not valid json");

        try
        {
            var store = new FileLibraryStore(badFile);
            Assert.Throws<DomainException>(() => store.List());
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }
}
EOF

if [ -f .gitignore ]; then
    if ! grep -qE '^/?data/?$' .gitignore; then
        printf "\ndata/\n" >> .gitignore
    fi
fi

if [ -f README.md ] && ! grep -q "Лабораторна 9:" README.md; then
    cat >> README.md <<'EOF'

## Лабораторна 9: Шляхи, JSON, конфігурація, Secrets

### Профілі та джерела конфігурації

Порядок підключення джерел у `src/Cli/Program.cs`:
1. `appsettings.json` (базові налаштування, у Git, без секретів).
2. `appsettings.{Environment}.json` (середовище визначається через `CROSSAPP_ENVIRONMENT`, за замовчуванням `Development`; `appsettings.Development.json` задає детальніший рівень логування `Information`).
3. `user-secrets` (`dotnet user-secrets init --project src/Cli` — зберігається поза репозиторієм у профілі користувача).
4. Змінні середовища з префіксом `CROSSAPP_` (вкладені ключі записуються через `__`, наприклад `CROSSAPP_Storage__DataPath`) та окрема змінна `CROSSAPP_DATA_PATH`.
5. Аргументи командного рядка (`--Storage:DataPath=...`).

### Таблиця ключів конфігурації

| Ключ конфігурації | Змінна середовища / приклад | Призначення |
|---|---|---|
| `EnvironmentName` | `CROSSAPP_ENVIRONMENT` | Назва профілю (`Development` / `Production`) |
| `Logging:MinimumLevel` | `CROSSAPP_Logging__MinimumLevel` | Мінімальний рівень логування |
| `Storage:DataPath` | `CROSSAPP_Storage__DataPath` або `CROSSAPP_DATA_PATH` | Каталог даних (відносний до `AppContext.BaseDirectory` або абсолютний) |
| `Storage:FileName` | `CROSSAPP_Storage__FileName` | Назва JSON-файлу сховища (`catalog.json`) |
| `Library:LoanDays` | `CROSSAPP_Library__LoanDays` | Строк видачі в днях |
| `Integration:ApiKey` | `CROSSAPP_Integration__ApiKey` або `dotnet user-secrets` | Секретний ключ інтеграції (не зберігати в `appsettings.json` і Git) |

### Приклади запусків (bash та PowerShell)

**bash:**
```bash
dotnet user-secrets init --project src/Cli
dotnet user-secrets set "Integration:ApiKey" "local-dev-key" --project src/Cli
CROSSAPP_DATA_PATH=/tmp/crossapp-data dotnet run --project src/Cli -- export
dotnet test
```

**PowerShell:**
```powershell
dotnet user-secrets init --project src/Cli
dotnet user-secrets set "Integration:ApiKey" "local-dev-key" --project src/Cli
$env:CROSSAPP_DATA_PATH = "C:\temp\crossapp-data"
dotnet run --project src/Cli -- export
dotnet test
```
EOF
fi

echo "=== Перевірка відсутності літералів шляхів у src/ ==="
if grep -rnE 'C:\\|/home/' src/ 2>/dev/null; then
    echo "УВАГА: знайдено літерали абсолютних шляхів у src/!"
    exit 1
else
    echo "OK: літералів абсолютних шляхів у src/ не знайдено."
fi

echo "=== Збірка та запуск тестів ==="
dotnet build
dotnet test
