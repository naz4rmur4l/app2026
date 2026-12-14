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
