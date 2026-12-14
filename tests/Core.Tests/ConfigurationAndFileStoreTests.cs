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
