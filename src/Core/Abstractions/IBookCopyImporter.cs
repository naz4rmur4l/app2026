using Core.Domain;

namespace Core.Abstractions;

public interface IBookCopyImporter
{
    Task<IReadOnlyList<BookCopy>> LoadAsync(string path, CancellationToken ct = default);
}
