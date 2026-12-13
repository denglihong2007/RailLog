using System.Globalization;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Extensions.Options;
using RailLog.API.Models;

namespace RailLog.API.Services;

public sealed partial class TicketGeneratorService(
    RailLogDatabase database,
    StationPinyinService stationPinyin,
    TicketRenderer renderer,
    HttpClient httpClient,
    IOptions<TicketPdfOptions> pdfOptions)
{
    private const string DefaultRestrictionText = "限乘当日当次车";
    private const string DefaultMemorialText = "仅供收藏纪念使用";
    private const string DefaultNoticeLine1 = "买票请到12306  发货请到95306";
    private const string DefaultNoticeLine2 = "中国铁路祝您旅途愉快";

    public async Task<TicketGenerationResult?> GenerateAsync(
        GenerateTicketRequest request,
        bool pdf,
        CancellationToken cancellationToken) =>
        await GenerateAsync(request, pdf, TicketText.Default, cancellationToken);

    private async Task<TicketGenerationResult?> GenerateAsync(
        GenerateTicketRequest request,
        bool pdf,
        TicketText text,
        CancellationToken cancellationToken)
    {
        var error = Validate(request, out var style);
        if (error is not null) throw new TicketRequestException(error);
        var details = await database.GetPublicTripDetailsAsync(request.TripId);
        if (details is null) return null;
        var trip = details.Trip;

        var ticketNumber = FormatTicketNumber(trip.TicketId);
        var trainNumber = TrainNumberClassifier.Normalize(trip.TrainNumber);
        var travelDate = trip.DepartureTime ?? trip.CreatedAt;
        var isConventional = TrainNumberClassifier.IsConventional(trip.TrainNumber, travelDate);
        // 结算日期跟着「打印日期」走，而不是乘车日期。本系统没有单独的出票时间，
        // 就把行程的录入时间当作打印日期，取它的次日。
        var settlementDate = trip.CreatedAt.AddDays(1)
            .ToString("MMdd", CultureInfo.InvariantCulture);
        var qrContent = TicketQrContent(trip.TicketId);
        // 硬纸板样张既不印拼音也没有二维码/条码，省掉 12306 与编码服务两次外部请求。
        var cardboardStyle = style == TicketStyle.Cardboard;
        var fromPinyinTask = cardboardStyle
            ? Task.FromResult(string.Empty)
            : stationPinyin.ResolveAsync(trip.FromStation, cancellationToken);
        var toPinyinTask = cardboardStyle
            ? Task.FromResult(string.Empty)
            : stationPinyin.ResolveAsync(trip.ToStation, cancellationToken);
        var codeTask = cardboardStyle
            ? Task.FromResult(Array.Empty<byte>())
            : DownloadCodeImageAsync(style, qrContent, cancellationToken);
        await Task.WhenAll(fromPinyinTask, toPinyinTask, codeTask);
        var cardboard = cardboardStyle
            ? CardboardTicketPolicy.Build(trip, travelDate, request.ShowHalfPrice,
                request.ValidityBasis, request.AirConditioning)
            : null;
        var data = new TicketRenderData(
            style,
            ticketNumber,
            trip.FromStation,
            await fromPinyinTask,
            trip.ToStation,
            await toPinyinTask,
            trainNumber,
            travelDate,
            FormatCarriageSeat(trip.SeatNumber, isConventional),
            trip.Price,
            FormatSeatClass(trip.SeatType, trip.RollingStock, request.AirConditioning),
            request.Passenger.Trim(),
            request.MaskedId.Trim(),
            text.Restriction,
            text.Memorial,
            text.NoticeLine1,
            text.NoticeLine2,
            $"{request.SerialPrefix.Trim()}{settlementDate}{ticketNumber}    JM",
            qrContent,
            ResolveValidityDays(travelDate, trip.ArrivalTime),
            cardboard);
        var bytes = pdf
            ? renderer.RenderPdf(data, await codeTask)
            : renderer.RenderPng(data, await codeTask, includeBackground: true);
        return new TicketGenerationResult(bytes, ticketNumber, style);
    }

    public async Task<TicketDownloadResult?> GenerateWebDownloadAsync(
        DownloadTicketPdfRequest request,
        CancellationToken cancellationToken)
    {
        await ValidatePdfPasswordAsync(request.Password);
        var normalizedKey = NormalizeDownloadKey(request.Key);
        var requestJson = await database.GetTicketPdfDownloadAsync(HashDownloadKey(normalizedKey));
        if (requestJson is null) throw new TicketPdfKeyException();
        var keyRequest = DeserializePdfRequest(requestJson);
        var generationRequests = NormalizePdfRequests(keyRequest);
        var text = ResolvePdfText(request);
        var pdfFiles = new List<TemporaryPdfFile>(generationRequests.Count);
        string? zipPath = null;
        try
        {
            foreach (var generationRequest in generationRequests)
            {
                var result = await GenerateAsync(
                    generationRequest, pdf: true, text, cancellationToken);
                if (result is null)
                {
                    DeleteTemporaryFiles(pdfFiles, zipPath);
                    return null;
                }

                var pdfPath = CreateTemporaryPath(".pdf");
                var pdfFile = new TemporaryPdfFile(
                    pdfPath,
                    $"RailLog_{result.TicketNumber}.pdf");
                pdfFiles.Add(pdfFile);
                await File.WriteAllBytesAsync(pdfPath, result.Bytes, cancellationToken);
            }

            if (pdfFiles.Count == 1)
            {
                var pdf = pdfFiles[0];
                return new TicketDownloadResult(pdf.Path, "application/pdf", pdf.FileName);
            }

            zipPath = CreateTemporaryPath(".zip");
            await using (var zipStream = new FileStream(
                zipPath,
                FileMode.CreateNew,
                FileAccess.Write,
                FileShare.None,
                bufferSize: 64 * 1024,
                options: FileOptions.Asynchronous | FileOptions.SequentialScan))
            {
                using var archive = new ZipArchive(zipStream, ZipArchiveMode.Create);
                foreach (var pdf in pdfFiles)
                {
                    var entry = archive.CreateEntry(pdf.FileName, CompressionLevel.Fastest);
                    await using var entryStream = entry.Open();
                    await using var pdfStream = new FileStream(
                        pdf.Path,
                        FileMode.Open,
                        FileAccess.Read,
                        FileShare.Read,
                        bufferSize: 64 * 1024,
                        options: FileOptions.Asynchronous | FileOptions.SequentialScan);
                    await pdfStream.CopyToAsync(entryStream, cancellationToken);
                }
            }

            DeleteTemporaryFiles(pdfFiles, null);
            return new TicketDownloadResult(
                zipPath,
                "application/zip",
                $"RailLog_车票排版_{pdfFiles.Count}张.zip");
        }
        catch
        {
            DeleteTemporaryFiles(pdfFiles, zipPath);
            throw;
        }
    }

    private static string CreateTemporaryPath(string extension) => Path.Combine(
        Path.GetTempPath(), $"raillog-ticket-{Guid.NewGuid():N}{extension}");

    private static void DeleteTemporaryFiles(
        IEnumerable<TemporaryPdfFile> pdfFiles,
        string? zipPath)
    {
        foreach (var pdf in pdfFiles)
        {
            try { File.Delete(pdf.Path); } catch (IOException) { }
        }
        if (zipPath is not null)
        {
            try { File.Delete(zipPath); } catch (IOException) { }
        }
    }

    public async Task<CreateTicketPdfKeyResponse?> CreatePdfKeyAsync(
        CreateTicketPdfKeyRequest request)
    {
        var generationRequests = NormalizePdfRequests(request);
        foreach (var generationRequest in generationRequests)
        {
            var error = Validate(generationRequest, out _);
            if (error is not null) throw new TicketRequestException(error);
            if (await database.GetPublicTripDetailsAsync(generationRequest.TripId) is null)
                return null;
        }

        var normalizedKey = Convert.ToHexString(RandomNumberGenerator.GetBytes(8));
        var displayKey = string.Join('-', Enumerable.Range(0, 4)
            .Select(index => normalizedKey.Substring(index * 4, 4)));
        var expiresAt = DateTime.Now.AddHours(24);
        await database.CreateTicketPdfDownloadAsync(
            HashDownloadKey(normalizedKey),
            JsonSerializer.Serialize(request with
            {
                TripIds = generationRequests.Select(item => item.TripId).ToList()
            }),
            expiresAt);
        return new CreateTicketPdfKeyResponse(displayKey, expiresAt);
    }

    private static IReadOnlyList<GenerateTicketRequest> NormalizePdfRequests(
        CreateTicketPdfKeyRequest request)
    {
        var tripIds = request.TripIds?.Distinct().ToList() ?? [];
        if (tripIds.Count == 0) throw new TicketRequestException("请至少选择一张车票");
        if (tripIds.Count > 50) throw new TicketRequestException("一次最多订购 50 张车票");
        if (tripIds.Any(tripId => tripId <= 0))
            throw new TicketRequestException("行程 ID 无效");
        return tripIds
            .Select(tripId => new GenerateTicketRequest(
                tripId,
                request.Style,
                request.Passenger,
                request.MaskedId,
                request.SerialPrefix,
                request.ShowHalfPrice,
                request.ValidityBasis,
                request.AirConditioning))
            .ToList();
    }

    private static CreateTicketPdfKeyRequest DeserializePdfRequest(string requestJson)
    {
        try
        {
            var request = JsonSerializer.Deserialize<CreateTicketPdfKeyRequest>(requestJson);
            if (request?.TripIds is not { Count: > 0 } || request.TripIds.Count > 50)
                throw new TicketPdfKeyException();
            return request;
        }
        catch (JsonException)
        {
            throw new TicketPdfKeyException();
        }
    }

    private static TicketText ResolvePdfText(DownloadTicketPdfRequest request) => new(
        NormalizePdfText(request.RestrictionText, DefaultRestrictionText),
        NormalizePdfText(request.MemorialText, DefaultMemorialText),
        NormalizePdfText(request.NoticeLine1, DefaultNoticeLine1),
        NormalizePdfText(request.NoticeLine2, DefaultNoticeLine2));

    private static string NormalizePdfText(string? value, string fallback)
    {
        if (value is null) return fallback;
        return value;
    }

    /// <summary>
    /// 下载密码优先取管理后台写入数据库的覆盖值，其次回退到
    /// appsettings 的 TicketPdf:DownloadPassword。后台只存哈希，
    /// 所以这里拿到的覆盖值本身就是要比对的摘要。
    /// </summary>
    private async Task ValidatePdfPasswordAsync(string? supplied)
    {
        if (string.IsNullOrEmpty(supplied) || supplied.Length > 256)
            throw new TicketPdfPasswordException();

        var stored = await database.GetTicketPasswordHashAsync();
        if (stored is not null)
        {
            // 数据库里存的是摘要：新版是带盐的 PBKDF2，旧版是无盐 SHA-256。
            if (!TicketPasswordHasher.Verify(supplied, stored.Value.Hash))
                throw new TicketPdfPasswordException();
            return;
        }

        var configured = pdfOptions.Value.DownloadPassword;
        if (string.IsNullOrWhiteSpace(configured))
            throw new TicketAssetException("服务端未配置 TicketPdf:DownloadPassword");
        var expectedHash = SHA256.HashData(Encoding.UTF8.GetBytes(configured));
        var suppliedHash = SHA256.HashData(Encoding.UTF8.GetBytes(supplied));
        if (!CryptographicOperations.FixedTimeEquals(expectedHash, suppliedHash))
            throw new TicketPdfPasswordException();
    }

    private static string NormalizeDownloadKey(string? value)
    {
        var normalized = new string((value ?? string.Empty)
            .Where(Uri.IsHexDigit)
            .Select(char.ToUpperInvariant)
            .ToArray());
        if (normalized.Length != 16) throw new TicketPdfKeyException();
        return normalized;
    }

    private static string HashDownloadKey(string value) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));

    private static int ResolveValidityDays(DateTime departure, DateTime? arrival)
    {
        var end = arrival ?? departure;
        return Math.Max(0, (end.Date - departure.Date).Days) + 1;
    }

    private static string TicketQrContent(long tripId) =>
        $"https://www.raillog.top/?trip=1&id={tripId}";

    // 06 版画 CODE128 条码，其余样式仍是二维码；两者都走同一个图片服务。
    private async Task<byte[]> DownloadCodeImageAsync(TicketStyle style, string content,
        CancellationToken cancellationToken)
    {
        var escaped = Uri.EscapeDataString(content);
        var path = style == TicketStyle.Red06
            // 条码按票面通栏的尺寸直接要，免得再被放大糊掉。
            ? $"barcode?text={escaped}&format=png&type=code128&width=1500&height=240"
            : $"qr?text={escaped}&format=png&light=ffffff00&margin=0";
        using var response = await httpClient.GetAsync(path, cancellationToken);
        response.EnsureSuccessStatusCode();
        const int maximumBytes = 2 * 1024 * 1024;
        if (response.Content.Headers.ContentLength > maximumBytes)
            throw new InvalidOperationException("票面编码图片过大");
        var bytes = await response.Content.ReadAsByteArrayAsync(cancellationToken);
        if (bytes.Length > maximumBytes) throw new InvalidOperationException("票面编码图片过大");
        return bytes;
    }

    private static string? Validate(GenerateTicketRequest request, out TicketStyle style)
    {
        style = string.IsNullOrWhiteSpace(request.Style)
            ? (TicketStyle)(-1)
            : request.Style.Trim().ToLowerInvariant() switch
        {
            "red" => TicketStyle.Red,
            "blue" => TicketStyle.Blue,
            "red06" => TicketStyle.Red06,
            "blue10" => TicketStyle.Blue10,
            "cardboard" => TicketStyle.Cardboard,
            _ => (TicketStyle)(-1),
        };
        if (!Enum.IsDefined(style)) return "车票样式只能是 red、blue、red06、blue10 或 cardboard";
        if (request.TripId <= 0) return "行程 ID 无效";
        if ((request.Passenger ?? string.Empty).Trim().Length > 30) return "乘车人长度不能超过 30 个字符";
        if ((request.MaskedId ?? string.Empty).Trim().Length > 30) return "脱敏身份证号码长度不能超过 30 个字符";
        if (string.IsNullOrWhiteSpace(request.SerialPrefix)) return "请输入票号前缀";
        if (!SerialPrefixRegex().IsMatch(request.SerialPrefix.Trim())) return "票号前缀必须是 10 位数字";
        return null;
    }

    // 票纸编号：首位字母表示十万位及以上，其后 6 位数字的首位恒为 0。
    // 例如 123456 → B023456（B 对应 1 个十万，余数 23456 补成 023456）。
    private static string FormatTicketNumber(long ticketId)
    {
        var series = ticketId / 100000;
        var serial = ticketId % 100000;
        return $"{FormatSeries(series)}{serial.ToString("D6", CultureInfo.InvariantCulture)}";
    }

    private static string FormatSeries(long series)
    {
        // A→0、B→1、…、Z→25；再往上按表格列名进位（26→AA）。
        var letters = new StringBuilder();
        do
        {
            letters.Insert(0, (char)('A' + (int)(series % 26)));
            series = series / 26 - 1;
        } while (series >= 0);
        return letters.ToString();
    }

    // 不再让用户勾选「普速显示新空调」：按车型自动识别。
    // 普速车底加 空调 / 新空调；非空调车与动车组都不加前缀——
    // 动车组的「二等座」「一等座」本身已经说明车底，磁票上不会再印「新空调」。
    // 硬纸板票面复用同一个分类器，它那边把动车组显示成「动车」。
    private static string FormatSeatClass(string? value, string? rollingStock,
        string airConditioning)
    {
        var seatClass = SeatTypeDisplay.NormalizeSubstitute(
            string.IsNullOrWhiteSpace(value) ? "未记录" : value.Trim());
        var air = TicketAirConditioningClassifier.Resolve(
            airConditioning, rollingStock, seatClass);
        var prefix = air switch
        {
            TicketAirConditioning.AirConditioned => "空调",
            TicketAirConditioning.NewAirConditioned => "新空调",
            _ => string.Empty,
        };
        if (prefix.Length == 0) return seatClass;
        return prefix + TicketAirConditioningClassifier.StripPrefix(seatClass);
    }

    private static string FormatCarriageSeat(string? value, bool isConventional)
    {
        var normalized = string.IsNullOrWhiteSpace(value) ? "未记录" : value.Trim();
        var carriage = CarriageSeatRegex().Match(normalized);
        var prefix = string.Empty;
        var seat = normalized;
        if (carriage.Success)
        {
            var car = carriage.Groups["car"].Value;
            // 加挂车厢按票面习惯写「加1车」，不补零；普通车厢仍补成「01车」。
            prefix = carriage.Groups["extra"].Value.Length > 0
                ? $"加{car}车"
                : $"{car.PadLeft(2, '0')}车";
            seat = carriage.Groups["seat"].Value;
        }

        if (isConventional)
        {
            var number = SeatNumberRegex().Match(seat);
            if (number.Success)
                seat = seat[..number.Index] + number.Value.PadLeft(3, '0') +
                       seat[(number.Index + number.Length)..];
        }
        else
        {
            var number = SeatNumberRegex().Match(seat);
            if (number.Success)
                seat = seat[..number.Index] + number.Value.PadLeft(2, '0') +
                       seat[(number.Index + number.Length)..];
        }
        return prefix + seat;
    }

    [GeneratedRegex("^[0-9]{10}$", RegexOptions.CultureInvariant)]
    private static partial Regex SerialPrefixRegex();

    [GeneratedRegex(@"^(?<extra>加?)(?<car>\d+)\s*车\s*(?<seat>.*)$", RegexOptions.CultureInvariant)]
    private static partial Regex CarriageSeatRegex();

    [GeneratedRegex(@"\d+", RegexOptions.CultureInvariant)]
    private static partial Regex SeatNumberRegex();

    private sealed record TicketText(
        string Restriction,
        string Memorial,
        string NoticeLine1,
        string NoticeLine2)
    {
        public static TicketText Default { get; } = new(
            DefaultRestrictionText,
            DefaultMemorialText,
            DefaultNoticeLine1,
            DefaultNoticeLine2);
    }
}

public sealed record TicketGenerationResult(byte[] Bytes, string TicketNumber, TicketStyle Style);
public sealed record TicketDownloadResult(string FilePath, string ContentType, string FileName);
public sealed record TemporaryPdfFile(string Path, string FileName);
public sealed class TicketRequestException(string message) : Exception(message);
public sealed class TicketPdfPasswordException : Exception;
public sealed class TicketPdfKeyException : Exception;
