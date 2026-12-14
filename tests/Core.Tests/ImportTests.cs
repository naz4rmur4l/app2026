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
