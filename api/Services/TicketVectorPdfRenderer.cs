using SkiaSharp;

namespace RailLog.API.Services;

internal sealed class TicketVectorPdfRenderer : ITicketDrawingBackend, IDisposable
{
    private const float RedTicketVerticalOffset = -(15f * 72f / 25.4f);
    private readonly TicketAssetStore _assets;
    private readonly SKTypeface _train;
    private readonly SKTypeface _id;
    private readonly SKTypeface _song;
    private SKTypeface? _newWei;
    private SKTypeface? _youYuan;
    private SKTypeface? _liSu;
    private readonly SKTypeface _hei;
    private readonly SKTypeface _arial;
    private readonly SKTypeface _times;
    private SKTypeface? _shanggu;
    private SKTypeface? _gothic;
    private SKTypeface? _kingHwa;
    private SKCanvas? _canvas;
    private SKBitmap? _code;
    private float _textScale = TicketLayout.TextScale;
    private int _canvasWidth = TicketLayout.CanvasWidth;
    private int _canvasHeight = TicketLayout.CanvasHeight;

    public TicketVectorPdfRenderer(TicketAssetStore assets)
    {
        _assets = assets;
        _train = SKTypeface.FromFile(assets.FontPath("CODE1.OTF"))
            ?? throw new TicketAssetException("无法读取车次字体");
        _id = SKTypeface.FromFile(assets.FontPath("PAPERTICKETS.OTF"))
            ?? throw new TicketAssetException("无法读取票纸字体");
        _song = SongTypeface(assets.FontPath("SimSun.ttc"));
        _hei = SystemTypeface("SimHei", '中', SKFontStyle.Bold);
        _arial = SystemTypeface("Arial", 'A', SKFontStyle.Normal);
        _times = SystemTypeface("Times New Roman", 'A', SKFontStyle.Normal);
    }

    public byte[] Render(TicketRenderData ticket, byte[] qrBytes)
    {
        using var qr = qrBytes.Length == 0 ? null : SKBitmap.Decode(qrBytes);
        if (ticket.Style != TicketStyle.Cardboard && qr is null)
            throw new TicketAssetException("条码图片格式无效");
        using var stream = new MemoryStream();
        using (var document = SKDocument.CreatePdf(stream))
        {
            (_canvasWidth, _canvasHeight) = TicketLayout.CanvasSize(ticket.Style);
            _textScale = TicketLayout.TextScaleFor(ticket.Style);
            var cardboard = ticket.Style == TicketStyle.Cardboard;
            // 硬纸板按 57mm × 25mm 的真实页面出 PDF；画布坐标仍是 1710 × 750。
            var pageWidth = cardboard ? 57f * 72f / 25.4f : _canvasWidth;
            var pageHeight = cardboard ? 25f * 72f / 25.4f : _canvasHeight;
            _canvas = document.BeginPage(pageWidth, pageHeight);
            _code = qr;
            try
            {
                if (cardboard)
                {
                    Canvas.Scale(pageWidth / _canvasWidth, pageHeight / _canvasHeight);
                    using var background = SKBitmap.Decode(_assets.CardboardBackgroundPath(
                            ticket.Cardboard?.Tint ?? CardboardTint.Yellow))
                        ?? throw new TicketAssetException("无法读取硬纸板底纹");
                    Canvas.DrawBitmap(background, new SKRect(
                        0, 0, _canvasWidth, _canvasHeight), SKSamplingOptions.Default, null);
                    TicketLayout.Draw(this, ticket, "pdf");
                }
                else
                {
                    if (ticket.Style is TicketStyle.Blue or TicketStyle.Blue10)
                    {
                        using var background = SKBitmap.Decode(_assets.BackgroundPath(TicketStyle.Blue))
                            ?? throw new TicketAssetException("无法读取蓝票底纹");
                        Canvas.DrawBitmap(background, new SKRect(
                            0, 0, TicketLayout.CanvasWidth, TicketLayout.CanvasHeight),
                            SKSamplingOptions.Default, null);
                    }
                    if (ticket.Style is (TicketStyle.Red or TicketStyle.Red06))
                    {
                        Canvas.Save();
                        Canvas.Translate(0, RedTicketVerticalOffset);
                        try { TicketLayout.Draw(this, ticket, "pdf"); }
                        finally { Canvas.Restore(); }
                    }
                    else
                    {
                        TicketLayout.Draw(this, ticket, "pdf");
                    }
                }
            }
            finally
            {
                _canvas = null;
                _code = null;
            }
            document.EndPage();
            document.Close();
        }
        return stream.ToArray();
    }

    public TicketTextMetrics Measure(string text, TicketFont spec)
    {
        using var font = CreateFont(spec, text);
        var width = font.MeasureText(text);
        var height = Scaled(spec.Size);
        return new(width, height, height + font.Metrics.Descent);
    }

    public TicketTextInk Ink(string text, TicketFont spec)
    {
        using var font = CreateFont(spec, text);
        font.MeasureText(text, out var bounds);
        var height = Scaled(spec.Size);
        return new(height + bounds.Top, height + bounds.Bottom, bounds.Left, bounds.Right);
    }

    public void DrawText(string text, float x, float y, TicketFont spec, TicketColor color,
        float scaleX = 1, float scaleY = 1)
    {
        using var font = CreateFont(spec, text);
        using var paint = Fill(color);
        Canvas.Save();
        Canvas.Translate(x, y);
        Canvas.Scale(scaleX, scaleY);
        Canvas.DrawText(text, 0, Scaled(spec.Size), SKTextAlign.Left, font, paint);
        Canvas.Restore();
    }

    public void DrawLine(float x1, float y1, float x2, float y2, TicketColor color, float width)
    {
        using var paint = Stroke(color, width);
        Canvas.DrawLine(x1, y1, x2, y2, paint);
    }

    public void DrawDashedRectangle(TicketRect bounds, TicketColor color, float width, float dash, float gap)
    {
        using var paint = Stroke(color, width);
        paint.PathEffect = SKPathEffect.CreateDash([dash, gap], 0);
        Canvas.DrawRect(new SKRect(bounds.Left, bounds.Top, bounds.Right, bounds.Bottom), paint);
    }

    public void DrawCode(TicketRect bounds, TicketColor color)
    {
        if (_code is null) return;
        using var paint = Fill(color);
        var sx = bounds.Width / _code.Width;
        var sy = bounds.Height / _code.Height;
        for (var y = 0; y < _code.Height; y++)
        {
            var start = -1;
            for (var x = 0; x <= _code.Width; x++)
            {
                var dark = x < _code.Width && IsDark(_code.GetPixel(x, y));
                if (dark && start < 0) start = x;
                if (!dark && start >= 0)
                {
                    Canvas.DrawRect(new SKRect(bounds.Left + start * sx, bounds.Top + y * sy,
                        bounds.Left + x * sx, bounds.Top + (y + 1) * sy), paint);
                    start = -1;
                }
            }
        }
    }

    public void DrawWatermark(string text, float centerX, float centerY, float angle, TicketFont spec,
        TicketColor color)
    {
        var metrics = Measure(text, spec);
        Canvas.Save();
        Canvas.Translate(centerX, centerY);
        Canvas.RotateDegrees(angle);
        DrawText(text, -metrics.Width / 2, -metrics.Height / 2, spec, color);
        Canvas.Restore();
    }

    private SKCanvas Canvas => _canvas ?? throw new InvalidOperationException("渲染上下文尚未初始化");

    private SKFont CreateFont(TicketFont spec, string text)
    {
        var typeface = Typeface(spec.Family, text);
        var embolden = spec.Bold && spec.Family != TicketFontFamily.Hei;
        return new(typeface, Scaled(spec.Size)) { Embolden = embolden };
    }

    private SKTypeface Typeface(TicketFontFamily family, string text)
    {
        var selected = family switch
        {
            TicketFontFamily.TrainCode => _train,
            TicketFontFamily.IdCode => _id,
            TicketFontFamily.Hei => _hei,
            TicketFontFamily.Arial => _arial,
            TicketFontFamily.Times => _times,
            TicketFontFamily.NewWei => NewWeiTypeface,
            TicketFontFamily.YouYuan => YouYuanTypeface,
            TicketFontFamily.LiSu => LiSuTypeface,
            TicketFontFamily.Shanggu => ShangguTypeface,
            TicketFontFamily.Gothic => GothicTypeface,
            TicketFontFamily.KingHwa => KingHwaTypeface,
            _ => _song
        };
        using var probe = new SKFont(selected);
        return probe.ContainsGlyphs(text) ? selected : _song;
    }

    private static bool IsDark(SKColor pixel) =>
        pixel.Alpha > 64 && pixel.Red + pixel.Green + pixel.Blue < 384;
    private float Scaled(float size) => size * _textScale;
    private static SKColor ToColor(TicketColor color) => new(color.R, color.G, color.B, color.A);
    private static SKPaint Fill(TicketColor color) =>
        new() { Color = ToColor(color), IsAntialias = true, Style = SKPaintStyle.Fill };
    private static SKPaint Stroke(TicketColor color, float width) =>
        new() { Color = ToColor(color), IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = width };

    // 三款硬纸板字体体积都不小，其他样式不加载。
    private SKTypeface ShangguTypeface => _shanggu ??=
        SKTypeface.FromFile(_assets.FontPath("ShangguSansHWSC-Bold.otf"))
        ?? throw new TicketAssetException("无法读取尚古黑体");

    private SKTypeface GothicTypeface => _gothic ??=
        SKTypeface.FromFile(_assets.FontPath("GothicMB101Pr6DeBold.otf"))
        ?? throw new TicketAssetException("无法读取ゴシックMB101");

    private SKTypeface KingHwaTypeface => _kingHwa ??=
        SKTypeface.FromFile(_assets.FontPath("KingHwaOldSong.ttf"))
        ?? throw new TicketAssetException("无法读取京华老宋体");

    private SKTypeface NewWeiTypeface => _newWei ??= SKTypeface.FromFile(_assets.FontPath("STXINWEI.TTF"))
        ?? throw new TicketAssetException("无法读取华文新魏");

    private SKTypeface LiSuTypeface => _liSu ??= SKTypeface.FromFile(_assets.FontPath("SIMLI.TTF"))
        ?? throw new TicketAssetException("无法读取隶书");

    private SKTypeface YouYuanTypeface => _youYuan ??= SKTypeface.FromFile(_assets.FontPath("SIMYOU.TTF"))
        ?? throw new TicketAssetException("无法读取幼圆");

    private static SKTypeface SongTypeface(string path)
    {
        var typeface = SKTypeface.FromFile(path) ?? throw new TicketAssetException("无法读取宋体");
        using var probe = new SKFont(typeface);
        if (probe.ContainsGlyph('中')) return typeface;
        typeface.Dispose();
        throw new TicketAssetException("宋体字库缺少中文字形");
    }

    private static SKTypeface SystemTypeface(string family, char sample, SKFontStyle style)
    {
        var preferred = SKFontManager.Default.MatchFamily(family, style);
        if (preferred is not null)
        {
            using var probe = new SKFont(preferred);
            if (probe.ContainsGlyph(sample)) return preferred;
        }
        preferred?.Dispose();
        return SKFontManager.Default.MatchCharacter(family, style, ["zh-CN", "zh-Hans"], sample)
            ?? throw new TicketAssetException($"服务器缺少字体 {family}");
    }

    public void Dispose()
    {
        _train.Dispose();
        _id.Dispose();
        _song.Dispose();
        _newWei?.Dispose();
        _youYuan?.Dispose();
        _liSu?.Dispose();
        _hei.Dispose();
        _arial.Dispose();
        _times.Dispose();
        _shanggu?.Dispose();
        _gothic?.Dispose();
        _kingHwa?.Dispose();
    }
}
