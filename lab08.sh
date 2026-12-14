#!/usr/bin/env bash
set -euo pipefail

mkdir -p src/Core src/Core/Abstractions src/Core/Domain src/Core/Services src/Core/Storage src/Cli tests

# 1. DomainException (ЛР 8, крок 2)
cat > src/Core/DomainException.cs <<'EOF'
namespace Core;

// Доменний виняток: порушення бізнес-правил (повторна видача, повернення невиданого примірника,
// закриття вже закритої видачі, невалідні дані при імпорті).
// Перевірки вхідних аргументів лишаються ArgumentException / ArgumentNullException / ArgumentOutOfRangeException.
public sealed class DomainException : Exception
{
    public DomainException() { }

    public DomainException(string message) : base(message) { }

    public DomainException(string message, Exception inner) : base(message, inner) { }
}
EOF

# 2. Оновлення BookCopy: бізнес-інваріанти кидають DomainException
cat > src/Core/Domain/BookCopy.cs <<'EOF'
using Core.Dto;

namespace Core.Domain;

public sealed class BookCopy
{
    public string Id { get; }
    public string Isbn { get; }
    public bool IsIssued { get; private set; }

    private BookCopy(string id, string isbn)
    {
        Id = id;
        Isbn = isbn;
    }

    // Єдиний спосіб створити примірник: усі перевірки аргументів тут.
    public static BookCopy Create(string id, string isbn)
    {
        if (string.IsNullOrWhiteSpace(id))
            throw new ArgumentException("Ідентифікатор примірника обов'язковий", nameof(id));
        if (string.IsNullOrWhiteSpace(isbn))
            throw new ArgumentException("ISBN не може бути порожнім", nameof(isbn));

        return new BookCopy(id.Trim(), isbn.Trim());
    }

    public void Issue()
    {
        if (IsIssued)
            throw new DomainException(
                $"Примірник {Id} вже виданий, повторна видача неможлива");

        IsIssued = true;
    }

    public void Return()
    {
        if (!IsIssued)
            throw new DomainException(
                $"Примірник {Id} не був виданий, повертати нічого");

        IsIssued = false;
    }

    // Мапінг у формат DTO і назад: знадобиться сховищу й асинхронному імпортеру.
    public BookCopyDto ToDto() => new(Id, Isbn, IsIssued);

    public static BookCopy FromDto(BookCopyDto dto)
    {
        ArgumentNullException.ThrowIfNull(dto);
        BookCopy copy = Create(dto.Id, dto.Isbn); // ті самі перевірки, що й при створенні
        if (dto.IsIssued)
            copy.Issue();
        return copy;
    }

    public override string ToString() =>
        $"{Id} [ISBN {Isbn}] — {(IsIssued ? "видано" : "у фонді")}";
}
EOF

# 3. Оновлення Loan: бізнес-інваріант закриття кидає DomainException
cat > src/Core/Domain/Loan.cs <<'EOF'
using Core.Dto;

namespace Core.Domain;

public sealed class Loan
{
    public string Id { get; }
    public string CopyId { get; }
    public string ReaderId { get; }
    public DateOnly IssuedOn { get; }
    public DateOnly? ReturnedOn { get; private set; }

    public bool IsClosed => ReturnedOn is not null;

    private Loan(string id, string copyId, string readerId, DateOnly issuedOn)
    {
        Id = id;
        CopyId = copyId;
        ReaderId = readerId;
        IssuedOn = issuedOn;
    }

    // Відкрити видачу: спочатку перевіряємо все і створюємо об'єкт,
    // і лише потім змінюємо стан примірника.
    public static Loan Open(string id, BookCopy copy, string readerId, DateOnly issuedOn)
    {
        ArgumentNullException.ThrowIfNull(copy);

        Loan loan = Create(id, copy.Id, readerId, issuedOn);
        copy.Issue(); // кидає DomainException, якщо примірник уже виданий
        return loan;
    }

    // Закрити видачу: усі перевірки йдуть до зміни стану.
    public void Close(BookCopy copy, DateOnly returnedOn)
    {
        ArgumentNullException.ThrowIfNull(copy);

        if (copy.Id != CopyId)
            throw new ArgumentException(
                $"Видача {Id} стосується примірника {CopyId}, а не {copy.Id}", nameof(copy));
        if (IsClosed)
            throw new DomainException(
                $"Видача {Id} вже закрита {ReturnedOn:yyyy-MM-dd}, повторно закрити не можна");
        EnsureNotBeforeIssue(returnedOn);

        copy.Return();            // може кинути DomainException, але ще до зміни ReturnedOn
        ReturnedOn = returnedOn;
    }

    public LoanDto ToDto() => new(Id, CopyId, ReaderId, IssuedOn, ReturnedOn);

    public static Loan FromDto(LoanDto dto)
    {
        ArgumentNullException.ThrowIfNull(dto);
        Loan loan = Create(dto.Id, dto.CopyId, dto.ReaderId, dto.IssuedOn);
        if (dto.ReturnedOn is DateOnly returnedOn)
        {
            loan.EnsureNotBeforeIssue(returnedOn);
            loan.ReturnedOn = returnedOn;
        }
        return loan;
    }

    private static Loan Create(string id, string copyId, string readerId, DateOnly issuedOn)
    {
        if (string.IsNullOrWhiteSpace(id))
            throw new ArgumentException("Ідентифікатор видачі обов'язковий", nameof(id));
        if (string.IsNullOrWhiteSpace(copyId))
            throw new ArgumentException("Ідентифікатор примірника обов'язковий", nameof(copyId));
        if (string.IsNullOrWhiteSpace(readerId))
            throw new ArgumentException("Ідентифікатор читача обов'язковий", nameof(readerId));

        return new Loan(id.Trim(), copyId.Trim(), readerId.Trim(), issuedOn);
    }

    private void EnsureNotBeforeIssue(DateOnly returnedOn)
    {
        if (returnedOn < IssuedOn)
            throw new ArgumentOutOfRangeException(nameof(returnedOn), returnedOn,
                $"Дата повернення {returnedOn:yyyy-MM-dd} раніша за дату видачі {IssuedOn:yyyy-MM-dd}");
    }

    public override string ToString() =>
        $"{Id}: примірник {CopyId}, читач {ReaderId}, видано {IssuedOn:yyyy-MM-dd}, " +
        (ReturnedOn is DateOnly r ? $"повернуто {r:yyyy-MM-dd}" : "не повернуто");
}
EOF

# 4. Асинхронний контракт імпорту (ЛР 8, крок 3)
cat > src/Core/Abstractions/IBookCopyImporter.cs <<'EOF'
using Core.Domain;

namespace Core.Abstractions;

public interface IBookCopyImporter
{
    Task<IReadOnlyList<BookCopy>> LoadAsync(string path, CancellationToken ct = default);
}
EOF

# 5. Реалізація асинхронного імпортера JSON із useAsync: true та кооперативним скасуванням
cat > src/Core/Storage/JsonBookCopyImporter.cs <<'EOF'
using System.Text.Json;
using Core.Abstractions;
using Core.Domain;
using Core.Dto;

namespace Core.Storage;

public sealed class JsonBookCopyImporter : IBookCopyImporter
{
    public async Task<IReadOnlyList<BookCopy>> LoadAsync(string path, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(path))
            throw new ArgumentException("Шлях до файлу не може бути порожнім.", nameof(path));

        ct.ThrowIfCancellationRequested();

        await using var stream = new FileStream(
            path,
            FileMode.Open,
            FileAccess.Read,
            FileShare.Read,
            bufferSize: 4096,
            useAsync: true);

        List<BookCopyDto>? dtos;
        try
        {
            dtos = await JsonSerializer.DeserializeAsync<List<BookCopyDto>>(
                stream,
                cancellationToken: ct);
        }
        catch (JsonException ex)
        {
            throw new DomainException($"Некоректний JSON у файлі {Path.GetFileName(path)}: {ex.Message}", ex);
        }

        if (dtos is null)
            throw new DomainException($"Файл {Path.GetFileName(path)} не містить списку.");

        var result = new List<BookCopy>(dtos.Count);
        for (var i = 0; i < dtos.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                result.Add(BookCopy.FromDto(dtos[i]));
            }
            catch (ArgumentException ex)
            {
                throw new DomainException($"Запис {i + 1}: {ex.Message}", ex);
            }
            catch (DomainException ex)
            {
                throw new DomainException($"Запис {i + 1}: {ex.Message}", ex);
            }
        }

        return result;
    }
}
EOF

# 6. LendingService: DomainException для відсутніх сутностей + ImportAsync (ЛР 8, крок 4)
cat > src/Core/Services/LendingService.cs <<'EOF'
using Core.Abstractions;
using Core.Domain;
using Core.Events;

namespace Core.Services;

public sealed class LendingService(ILibraryStore store)
{
    // Строк видачі в днях: від нього рахується DueDate у події.
    public const int LoanDays = 14;

    private readonly ILibraryStore _store = store ?? throw new ArgumentNullException(nameof(store));

    // Подія змін. Підписатися (+=) і відписатися (-=) може будь-хто, викликати лише цей клас.
    public event EventHandler<LibraryChangedEventArgs>? Changed;

    // Єдине місце, де піднімається подія. ?. — підписників може не бути.
    private void OnChanged(LibraryChangedEventArgs args) => Changed?.Invoke(this, args);

    public BookCopy AddCopy(string isbn)
    {
        var copy = BookCopy.Create(Guid.NewGuid().ToString("N")[..8], isbn);
        _store.Add(copy);
        OnChanged(new LibraryChangedEventArgs(copy.Id, LibraryChangeKind.BookAdded)); // після зміни, не до
        return copy;
    }

    public Loan IssueCopy(string copyId, string readerId, DateOnly issuedOn)
    {
        var copy = _store.GetById(copyId)
            ?? throw new DomainException($"Немає примірника з id={copyId}.");
        var loan = Loan.Open(Guid.NewGuid().ToString("N")[..8], copy, readerId, issuedOn); // інваріант може кинути DomainException: тоді події не буде
        _store.Update(copy);
        OnChanged(new LibraryChangedEventArgs(copy.Id, LibraryChangeKind.CopyIssued,
            loan.ReaderId, issuedOn.AddDays(LoanDays)));
        return loan;
    }

    public void ReturnCopy(string copyId)
    {
        var copy = _store.GetById(copyId)
            ?? throw new DomainException($"Немає примірника з id={copyId}.");
        copy.Return();
        _store.Update(copy);
        OnChanged(new LibraryChangedEventArgs(copy.Id, LibraryChangeKind.CopyReturned));
    }

    // ЛР 8: асинхронний імпорт із ручним DI (імпортер приходить параметром) та кооперативним скасуванням.
    public async Task<int> ImportAsync(
        IBookCopyImporter importer,
        string path,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(importer);

        var items = await importer.LoadAsync(path, ct);
        var added = 0;

        foreach (var item in items)
        {
            ct.ThrowIfCancellationRequested();
            if (_store.GetById(item.Id) is not null)
                continue; // ідемпотентність імпорту

            _store.Add(item);
            OnChanged(new LibraryChangedEventArgs(item.Id, LibraryChangeKind.BookAdded));
            added++;
        }

        return added;
    }

    public IReadOnlyList<BookCopy> All() => _store.List();

    public BookCopy? Find(string id) => _store.GetById(id);

    // Func<BookCopy, bool>: критерій пошуку задає той, хто викликає.
    public IReadOnlyList<BookCopy> FindAll(Func<BookCopy, bool> predicate) =>
        _store.List().Where(predicate).ToList();
}
EOF

# 7. Cli/Program.cs: top-level await, Ctrl+C, підкоманда import-json + роздільна обробка винятків (ЛР 8, крок 5)
cat > src/Cli/Program.cs <<'EOF'
using System.Text;
using Core;
using Core.Abstractions;
using Core.Domain;
using Core.Events;
using Core.Services;
using Core.Storage;

Console.OutputEncoding = Encoding.UTF8; // щоб кирилиця читалась у консолі Windows

// Підкоманда: перший аргумент, що не починається з "--" (прапорець --file підкомандою не вважається).
string? command = args.FirstOrDefault(a => !a.StartsWith("--"));

// Попередні лабораторні лишаються доступними: шлях до CSV (лаб. 3) і --domain (лаб. 4).
if (command is not null && !command.StartsWith("report-") && command != "import-json")
    return Demos.RunImport(command);
if (args.Contains("--domain"))
    return Demos.RunDomain();

// ===== Composition root: єдине місце, де названо конкретні класи =====
bool useFile = args.Contains("--file");
string dataPath = Path.Combine(AppContext.BaseDirectory, "data", "catalog.json");
ILibraryStore store = useFile
    ? new FileLibraryStore(dataPath)
    : new InMemoryLibraryStore(SampleData.Copies());
var service = new LendingService(store);
// =====================================================================

// ===== Лаб. 8: асинхронний імпорт JSON із підтримкою Ctrl+C / таймауту =====
if (command == "import-json")
{
    string importPath = args.SkipWhile(a => a != "import-json").Skip(1).FirstOrDefault(a => !a.StartsWith("--"))
        ?? dataPath;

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
// =========================================================================

// Лаб. 7: підкоманди звітів report-*
if (command is not null)
    return ReportCommands.Run(command, service);

Console.WriteLine($"Сховище: {store.GetType().Name}");
if (useFile)
    Console.WriteLine($"Файл даних: {Path.GetFullPath(dataPath)}");
Console.WriteLine($"Записів на старті: {service.All().Count}");

// ===== Лаб. 6: підписка на події (Core лише піднімає подію) =====
var logPath = Path.Combine(AppContext.BaseDirectory, "logs", "app.log");
Directory.CreateDirectory(Path.GetDirectoryName(logPath)!);

// Підписник 1: локальний метод (його можна згодом зняти через -=).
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

// Підписник 2: лямбда із замиканням над локальною змінною changes.
int changes = 0;
service.Changed += (_, _) => changes++;
// ================================================================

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

BookCopy? found = service.Find(created.Id.ToUpperInvariant()); // пошук не залежить від регістру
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
    service.IssueCopy(created.Id, "R-102", today);   // успіх: подія є
    service.IssueCopy(created.Id, "R-103", today);   // інваріант: події немає
});
Try("додати дубль id у сховище",
    () => store.Add(BookCopy.Create(created.Id.ToUpperInvariant(), "978-966-00-0002-1")));
Console.WriteLine($"Подій отримано: {changes}");

Console.WriteLine();
Console.WriteLine("=== Сценарій 3: відписка ===");
service.Changed -= OnLibraryChanged;
service.ReturnCopy(created.Id); // тиха операція для консолі й файлу
Console.WriteLine($"Подій отримано: {changes}"); // лічильник-лямбда ще підписаний: +1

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
Console.WriteLine("Асинхронний імпорт (лаб. 8): dotnet run --project src/Cli -- import-json [шлях.json]");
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

# 8. Створення проєкту unit-тестів tests/Core.Tests (лише з посиланням на Core)
if [ ! -f tests/Core.Tests/Core.Tests.csproj ]; then
    dotnet new xunit -n Core.Tests -o tests/Core.Tests -f net10.0 --force
    rm -f tests/Core.Tests/UnitTest1.cs
fi

# Додаємо проєкт тестів до solution (підтримка .slnx або .sln)
if [ -f CrossApp.slnx ]; then
    dotnet sln CrossApp.slnx add tests/Core.Tests/Core.Tests.csproj >/dev/null 2>&1 || true
else
    dotnet sln add tests/Core.Tests/Core.Tests.csproj >/dev/null 2>&1 || true
fi

dotnet add tests/Core.Tests/Core.Tests.csproj reference src/Core/Core.csproj >/dev/null 2>&1 || true

# 9. Тестові дані (ізольовані в tests/Core.Tests, без використання SampleData чи data/)
cat > tests/Core.Tests/TestData.cs <<'EOF'
using Core.Domain;
using Core.Dto;

namespace Core.Tests;

internal static class TestData
{
    public static IReadOnlyList<BookCopy> Copies() =>
    [
        BookCopy.FromDto(new BookCopyDto("T-01", "ISBN-111", true)),
        BookCopy.FromDto(new BookCopyDto("T-02", "ISBN-111", false)),
        BookCopy.FromDto(new BookCopyDto("T-03", "ISBN-111", true)),
        BookCopy.FromDto(new BookCopyDto("T-04", "ISBN-222", false)),
        BookCopy.FromDto(new BookCopyDto("T-05", "ISBN-333", false))
    ];

    public static IReadOnlyList<Loan> Loans(DateOnly today) =>
    [
        Loan.FromDto(new LoanDto("L-01", "T-01", "R-2", today.AddDays(-20), null)),
        Loan.FromDto(new LoanDto("L-02", "T-03", "R-1", today.AddDays(-18), null)),
        Loan.FromDto(new LoanDto("L-03", "T-02", "R-1", today.AddDays(-10), today.AddDays(-5)))
    ];
}
EOF

# 10. Тести LendingService (інваріанти, подія, скасування)
cat > tests/Core.Tests/LendingServiceTests.cs <<'EOF'
using Core;
using Core.Events;
using Core.Services;
using Core.Storage;
using Xunit;

namespace Core.Tests;

public sealed class LendingServiceTests
{
    [Fact]
    public void ReturnCopy_WhenNotIssued_ThrowsDomainException_AndKeepsState()
    {
        var store = new InMemoryLibraryStore();
        var service = new LendingService(store);
        var copy = service.AddCopy("978-966-00-0001-4");

        Assert.Throws<DomainException>(() => service.ReturnCopy(copy.Id));
        Assert.False(store.GetById(copy.Id)!.IsIssued);
    }

    [Fact]
    public void IssueCopy_WhenAlreadyIssued_ThrowsDomainException_AndDoesNotRaiseEvent()
    {
        var store = new InMemoryLibraryStore();
        var service = new LendingService(store);
        var copy = service.AddCopy("978-966-00-0001-4");
        var today = new DateOnly(2026, 12, 14);
        service.IssueCopy(copy.Id, "R-1", today);

        var events = new List<LibraryChangedEventArgs>();
        service.Changed += (_, e) => events.Add(e);

        Assert.Throws<DomainException>(() => service.IssueCopy(copy.Id, "R-2", today));
        Assert.Empty(events);
    }

    [Fact]
    public void AddCopy_RaisesChangedExactlyOnce()
    {
        var service = new LendingService(new InMemoryLibraryStore());
        var events = new List<LibraryChangedEventArgs>();
        service.Changed += (_, e) => events.Add(e);

        service.AddCopy("978-966-00-0002-1");

        Assert.Single(events);
        Assert.Equal(LibraryChangeKind.BookAdded, events[0].Kind);
    }

    [Fact]
    public async Task ImportAsync_WhenAlreadyCancelled_ThrowsOperationCanceledException()
    {
        using var cts = new CancellationTokenSource();
        await cts.CancelAsync();
        var service = new LendingService(new InMemoryLibraryStore());

        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            () => service.ImportAsync(new JsonBookCopyImporter(), "any.json", cts.Token));
    }
}
EOF

# 11. Тести ReportService (Theory + детермінований топ-N)
cat > tests/Core.Tests/ReportServiceTests.cs <<'EOF'
using Core.Reports;
using Xunit;

namespace Core.Tests;

public sealed class ReportServiceTests
{
    [Theory]
    [InlineData("ISBN-111", 3)]
    [InlineData("ISBN-222", 1)]
    [InlineData("ISBN-333", 1)]
    public void ByIsbn_CountsExpectedCopies(string isbn, int expectedCount)
    {
        var summary = ReportService.ByIsbn(TestData.Copies());
        var row = Assert.Single(summary, x => x.Key == isbn);
        Assert.Equal(expectedCount, row.Count);
    }

    [Fact]
    public void TopReaders_IsDeterministic()
    {
        var today = new DateOnly(2026, 12, 14);
        var top = ReportService.TopReaders(TestData.Loans(today), 2);

        Assert.Equal(["R-1", "R-2"], top.Select(x => x.ReaderId).ToArray());
    }
}
EOF

# 12. Тести JsonBookCopyImporter (невалідний запис у тимчасовому файлі з очищенням у finally)
cat > tests/Core.Tests/ImportTests.cs <<'EOF'
using Core;
using Core.Services;
using Core.Storage;
using Xunit;

namespace Core.Tests;

public sealed class ImportTests
{
    [Fact]
    public async Task ImportAsync_WithInvalidRecord_ThrowsDomainException_AndDeletesTempFile()
    {
        var tempFile = Path.Combine(Path.GetTempPath(), $"crossapp_lab08_{Guid.NewGuid():N}.json");
        await File.WriteAllTextAsync(tempFile, """
            [
              { "Id": "C-100", "Isbn": "978-966-00-0001-4", "IsIssued": false },
              { "Id": "", "Isbn": "978-966-00-0002-1", "IsIssued": false }
            ]
            """);

        try
        {
            var service = new LendingService(new InMemoryLibraryStore());
            var ex = await Assert.ThrowsAsync<DomainException>(
                () => service.ImportAsync(new JsonBookCopyImporter(), tempFile));

            Assert.Contains("Запис 2", ex.Message);
        }
        finally
        {
            if (File.Exists(tempFile))
                File.Delete(tempFile);
        }
    }

    [Fact]
    public async Task ImportAsync_ValidTempFile_ImportsIdempotently_AndRaisesEvents()
    {
        var tempFile = Path.Combine(Path.GetTempPath(), $"crossapp_lab08_{Guid.NewGuid():N}.json");
        await File.WriteAllTextAsync(tempFile, """
            [
              { "Id": "C-201", "Isbn": "978-966-00-0001-4", "IsIssued": false },
              { "Id": "C-202", "Isbn": "978-966-00-0002-1", "IsIssued": true }
            ]
            """);

        try
        {
            var store = new InMemoryLibraryStore();
            var service = new LendingService(store);
            var raised = 0;
            service.Changed += (_, _) => raised++;

            var firstImport = await service.ImportAsync(new JsonBookCopyImporter(), tempFile);
            var secondImport = await service.ImportAsync(new JsonBookCopyImporter(), tempFile);

            Assert.Equal(2, firstImport);
            Assert.Equal(0, secondImport);
            Assert.Equal(2, raised);
            Assert.Equal(2, store.List().Count);
        }
        finally
        {
            if (File.Exists(tempFile))
                File.Delete(tempFile);
        }
    }
}
EOF

# 13. Оновлення README.md (структура + інструкція для ЛР 8)
if [ -f README.md ]; then
    awk '{print} /Events\/ +LibraryChangeKind/ && !d {print "          DomainException.cs                           # власний доменний виняток (лаб. 8)"; d=1}' README.md > README.tmp && mv README.tmp README.md
    awk '{print} /Abstractions\/ +ILibraryStore/ && !a {print "                        IBookCopyImporter.cs            # асинхронний контракт імпорту (лаб. 8)"; a=1}' README.md > README.tmp && mv README.tmp README.md
    awk '{print} /Storage\/ +FileLibraryStore/ && !s {print "                   JsonBookCopyImporter.cs              # async JSON-імпорт (лаб. 8)"; s=1}' README.md > README.tmp && mv README.tmp README.md

    if ! grep -q "Лабораторна 8:" README.md; then
        cat >> README.md <<'EOF'

## Лабораторна 8: async/await, скасування, доменні винятки, unit-тести Core

- **Доменні винятки (`DomainException`):** порушення бізнес-правил (повторна видача, повернення невиданого примірника, закриття закритої видачі, невалідний запис при імпорті) кидають `DomainException`, тоді як перевірки вхідних аргументів лишаються `ArgumentException` / `ArgumentNullException` / `ArgumentOutOfRangeException`.
- **Асинхронний імпорт (`IBookCopyImporter` / `JsonBookCopyImporter`):** використовує `FileStream(..., useAsync: true)` та `JsonSerializer.DeserializeAsync(..., cancellationToken: ct)` без блокувальних `.Result` / `.Wait()` і без `Task.Run`.
- **Кооперативне скасування:** `CancellationToken` передається з `Cli` (`Console.CancelKeyPress` / `--timeout`) через `LendingService.ImportAsync` у `JsonBookCopyImporter.LoadAsync`, де перевіряється у циклі через `ct.ThrowIfCancellationRequested()`.
- **Unit-тести (`tests/Core.Tests`):** xUnit-проєкт посилається лише на `Core` і використовує `InMemoryLibraryStore` (а також тимчасові файли в `Path.GetTempPath()`, що видаляються у `finally`).

### Запуск тестів та перевірка скасування

    dotnet test
    dotnet run --project src/Cli -- import-json
    dotnet run --project src/Cli -- import-json --timeout
EOF
    fi
fi

# 14. Самоперевірка правил ЛР 8 (відсутність .Result, .Wait(), async void)
echo "=== Перевірка відсутності .Result / .Wait() / async void ==="
if grep -rnE '\.Result\b|\.Wait\s*\(|async\s+void\b' src/ tests/ 2>/dev/null; then
    echo "УВАГА: знайдено заборонені конструкції (.Result, .Wait() або async void)!"
    exit 1
else
    echo "OK: заборонених конструкцій не знайдено."
fi

# 15. Збірка та запуск тестів
echo "=== Збірка та запуск тестів ==="
dotnet build
dotnet test
