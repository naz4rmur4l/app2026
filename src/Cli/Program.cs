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
