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
