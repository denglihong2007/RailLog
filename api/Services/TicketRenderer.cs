using System.Drawing;
using System.Drawing.Imaging;

namespace RailLog.API.Services;

public sealed class TicketRenderer(TicketAssetStore assets)
{
    public const int CanvasWidth = TicketLayoutRenderer.CanvasWidth;
    public const int CanvasHeight = TicketLayoutRenderer.CanvasHeight;
    private const int RedPngPadding = 64;

    public byte[] RenderPng(TicketRenderData ticket, byte[] codeBytes, bool includeBackground)
    {
        using var bitmap = RenderBitmap(ticket, codeBytes, includeBackground);
        using var stream = new MemoryStream();
        if (includeBackground && ticket.Style is (TicketStyle.Red or TicketStyle.Red06))
        {
            using var expanded = AddRedPngBackground(bitmap);
            expanded.Save(stream, ImageFormat.Png);
        }
        else
        {
            bitmap.Save(stream, ImageFormat.Png);
        }
        return stream.ToArray();
    }

    public byte[] RenderPdf(TicketRenderData ticket, byte[] codeBytes)
    {
        using var renderer = new TicketVectorPdfRenderer(assets);
        return renderer.Render(ticket, codeBytes);
    }

    private Bitmap RenderBitmap(TicketRenderData ticket, byte[] codeBytes, bool includeBackground)
    {
        using var renderer = new TicketLayoutRenderer(assets);
        if (includeBackground && !renderer.TrySetBackground(ticket, out var backgroundError))
            throw new TicketAssetException($"无法读取车票底纹：{backgroundError}");
        // 硬纸板样张没有二维码/条码，不需要准备编码图片。
        if (ticket.Style != TicketStyle.Cardboard &&
            !renderer.TrySetCodeImage(codeBytes, out var codeError))
            throw new TicketAssetException($"条码图片格式无效：{codeError}");
        return renderer.Render(ticket);
    }

    private static Bitmap AddRedPngBackground(Bitmap ticket)
    {
        var expanded = new Bitmap(ticket.Width + RedPngPadding * 2,
            ticket.Height + RedPngPadding * 2, PixelFormat.Format32bppPArgb);
        expanded.SetResolution(ticket.HorizontalResolution, ticket.VerticalResolution);
        using var graphics = Graphics.FromImage(expanded);
        graphics.Clear(Color.White);
        graphics.DrawImageUnscaled(ticket, RedPngPadding, RedPngPadding);
        return expanded;
    }
}

public sealed record TicketRenderData(
    TicketStyle Style,
    string TicketNumber,
    string FromStation,
    string FromPinyin,
    string ToStation,
    string ToPinyin,
    string TrainNumber,
    DateTime Departure,
    string CarriageSeat,
    double Price,
    string SeatClass,
    string Passenger,
    string MaskedId,
    string RestrictionText,
    string MemorialText,
    string NoticeLine1,
    string NoticeLine2,
    string SerialNumber,
    string QrContent,
    int ValidityDays,
    CardboardTicketData? Cardboard = null,
    double MileageKm = 0);

public enum CardboardTint
{
    Red,
    Blue,
    OrangeYellow,
    Purple,
    Green,
}

/// <summary>硬纸板票面需要的展示字段，全部由行程数据在服务端算好。</summary>
public sealed record CardboardTicketData(
    string SeatClass,
    string ViaText,
    string TrainNumber,
    double HalfPrice,
    int ValidityDays,
    CardboardTint Tint,
    bool HasAirConditioningLine,
    int AccelerationLines,
    bool ShowHalfPrice);
