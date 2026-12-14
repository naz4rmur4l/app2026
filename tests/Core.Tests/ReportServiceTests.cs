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
