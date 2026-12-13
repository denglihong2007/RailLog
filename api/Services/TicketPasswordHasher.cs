using System.Security.Cryptography;
using System.Text;

namespace RailLog.API.Services;

/// <summary>
/// 网页端 PDF 下载密码的摘要工具。
///
/// 新版用 PBKDF2-SHA256，每条记录带独立随机盐，迭代次数足够高，
/// 数据库（或备份）泄露后也无法用字典直接还原明文。
///
/// 旧版只存单次 SHA-256 的十六进制摘要（无盐），读取时仍按旧格式比对，
/// 这样升级后管理员已经设置过的密码不会失效；管理员下次重新设置时
/// 会自动换成新版格式。
/// </summary>
public static class TicketPasswordHasher
{
    private const string Prefix = "pbkdf2:";
    private const int Iterations = 210_000;
    private const int SaltSize = 16;
    private const int HashSize = 32;

    /// <summary>生成带盐的 PBKDF2 摘要，格式为 <c>pbkdf2:{saltHex}:{hashHex}</c>。</summary>
    public static string Hash(string password)
    {
        var salt = RandomNumberGenerator.GetBytes(SaltSize);
        var hash = Rfc2898DeriveBytes.Pbkdf2(
            password,
            salt,
            Iterations,
            HashAlgorithmName.SHA256,
            HashSize);
        return $"{Prefix}{Convert.ToHexString(salt)}:{Convert.ToHexString(hash)}";
    }

    /// <summary>校验密码，支持新版 PBKDF2 与旧版单次 SHA-256 两种格式。</summary>
    public static bool Verify(string password, string? stored)
    {
        if (string.IsNullOrEmpty(stored)) return false;

        if (stored.StartsWith(Prefix, StringComparison.Ordinal))
        {
            var parts = stored[Prefix.Length..].Split(':');
            if (parts.Length != 2) return false;
            byte[] salt;
            byte[] expected;
            try
            {
                salt = Convert.FromHexString(parts[0]);
                expected = Convert.FromHexString(parts[1]);
            }
            catch (FormatException)
            {
                return false;
            }
            if (salt.Length == 0 || expected.Length == 0) return false;
            var actual = Rfc2898DeriveBytes.Pbkdf2(
                password,
                salt,
                Iterations,
                HashAlgorithmName.SHA256,
                expected.Length);
            return CryptographicOperations.FixedTimeEquals(expected, actual);
        }

        // 旧格式：单次 SHA-256，没有盐。
        byte[] legacy;
        try
        {
            legacy = Convert.FromHexString(stored);
        }
        catch (FormatException)
        {
            return false;
        }
        var actualLegacy = SHA256.HashData(Encoding.UTF8.GetBytes(password));
        return CryptographicOperations.FixedTimeEquals(legacy, actualLegacy);
    }
}
