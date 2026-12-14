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
