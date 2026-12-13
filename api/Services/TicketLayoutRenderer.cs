using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;

namespace RailLog.API.Services;

internal sealed class TicketLayoutRenderer : ITicketDrawingBackend, IDisposable
{
    public const int CanvasWidth = TicketLayout.CanvasWidth;
    public const int CanvasHeight = TicketLayout.CanvasHeight;
    private readonly TicketAssetStore _assets;
    private readonly Lazy<PrivateFontResource?> _songFont;
    private readonly Lazy<PrivateFontResource?> _newWeiFont;
    private readonly Lazy<PrivateFontResource?> _youYuanFont;
    private readonly Lazy<PrivateFontResource?> _liSuFont;
    private readonly Lazy<PrivateFontResource?> _trainCodeFont;
    private readonly Lazy<PrivateFontResource?> _idCodeFont;
    private readonly Lazy<PrivateFontResource?> _shangguFont;
    private readonly Lazy<PrivateFontResource?> _gothicFont;
    private readonly Lazy<PrivateFontResource?> _kingHwaFont;
    private readonly Dictionary<(string Text, string Family, FontStyle Style, float Size), TicketTextInk> _inks = new();
    private Image? _background;
    private Image? _codeImage;
    private Graphics? _graphics;
    private float _textScale = TicketLayout.TextScale;

    public TicketLayoutRenderer(TicketAssetStore assets)
    {
        _assets = assets;
        _songFont = new(() => LoadPrivateFont(_assets.FontPath("SimSun.ttc")));
        _newWeiFont = new(() => LoadPrivateFont(_assets.FontPath("STXINWEI.TTF")));
        _youYuanFont = new(() => LoadPrivateFont(_assets.FontPath("SIMYOU.TTF")));
        _liSuFont = new(() => LoadPrivateFont(_assets.FontPath("SIMLI.TTF")));
        _trainCodeFont = new(() => LoadPrivateFont(_assets.FontPath("CODE1.OTF")));
        _idCodeFont = new(() => LoadPrivateFont(_assets.FontPath("PAPERTICKETS.OTF")));
        _shangguFont = new(() => LoadPrivateFont(_assets.FontPath("ShangguSansHWSC-Bold.otf")));
        _gothicFont = new(() => LoadPrivateFont(_assets.FontPath("GothicMB101Pr6DeBold.otf")));
        _kingHwaFont = new(() => LoadPrivateFont(_assets.FontPath("KingHwaOldSong.ttf")));
    }

    public bool TrySetBackground(TicketRenderData ticket, out string? error)
    {
        try
        {
            var path = ticket.Style == TicketStyle.Cardboard
                ? _assets.CardboardBackgroundPath(ticket.Cardboard?.Tint ?? CardboardTint.Yellow)
                : _assets.BackgroundPath(ticket.Style);
            using var source = Image.FromFile(path);
            using var sourceBitmap = new Bitmap(source);
            var clone = new Bitmap(sourceBitmap.Width, sourceBitmap.Height, PixelFormat.Format32bppPArgb);
            using (var graphics = Graphics.FromImage(clone))
                graphics.DrawImage(sourceBitmap, new Rectangle(0, 0, clone.Width, clone.Height),
                    new Rectangle(0, 0, sourceBitmap.Width, sourceBitmap.Height), GraphicsUnit.Pixel);
            _background?.Dispose();
            _background = clone;
            error = null;
            return true;
        }
        catch (Exception exception)
        {
            error = exception.Message;
            return false;
        }
    }

    public bool TrySetCodeImage(byte[] bytes, out string? error)
    {
        try
        {
            using var stream = new MemoryStream(bytes);
            using var source = Image.FromStream(stream, true, true);
            var clone = new Bitmap(source.Width, source.Height, PixelFormat.Format32bppPArgb);
            using (var graphics = Graphics.FromImage(clone))
            {
                graphics.CompositingMode = CompositingMode.SourceCopy;
                graphics.DrawImage(source, new Rectangle(0, 0, clone.Width, clone.Height),
                    new Rectangle(0, 0, source.Width, source.Height), GraphicsUnit.Pixel);
            }
            _codeImage?.Dispose();
            _codeImage = clone;
            error = null;
            return true;
        }
        catch (Exception exception)
        {
            error = exception.Message;
            return false;
        }
    }

    public Bitmap Render(TicketRenderData ticket)
    {
        var (width, height) = TicketLayout.CanvasSize(ticket.Style);
        _textScale = TicketLayout.TextScaleFor(ticket.Style);
        var bitmap = new Bitmap(width, height, PixelFormat.Format32bppPArgb);
        bitmap.SetResolution(144, 144);
        using var graphics = Graphics.FromImage(bitmap);
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
        graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        graphics.Clear(Color.Transparent);
        if (_background is not null)
            graphics.DrawImage(_background, new Rectangle(0, 0, width, height),
                new Rectangle(0, 0, _background.Width, _background.Height), GraphicsUnit.Pixel);
        _graphics = graphics;
        try { TicketLayout.Draw(this, ticket, "png"); }
        finally { _graphics = null; }
        return bitmap;
    }

    public TicketTextMetrics Measure(string text, TicketFont spec)
    {
        using var font = CreateFont(spec);
        using var format = new StringFormat(StringFormat.GenericTypographic);
        var size = Graphics.MeasureString(text, font, int.MaxValue, format);
        return new(size.Width, size.Height, size.Height);
    }

    public TicketTextInk Ink(string text, TicketFont spec)
    {
        using var font = CreateFont(spec);
        using var format = new StringFormat(StringFormat.GenericTypographic);
        var size = Graphics.MeasureString(text, font, int.MaxValue, format);
        return InkOf(font, text, size.Width);
    }

    public void DrawText(string text, float x, float y, TicketFont spec, TicketColor color,
        float scaleX = 1, float scaleY = 1)
    {
        using var font = CreateFont(spec);
        using var brush = new SolidBrush(ToColor(color));
        using var format = new StringFormat(StringFormat.GenericTypographic);
        var state = Graphics.Save();
        Graphics.TranslateTransform(x, y);
        Graphics.ScaleTransform(scaleX, scaleY);
        DrawWeightedString(text, font, brush, 0, 0, format, spec.Bold);
        Graphics.Restore(state);
    }

    public void DrawLine(float x1, float y1, float x2, float y2, TicketColor color, float width)
    {
        using var pen = new Pen(ToColor(color), width)
            { StartCap = LineCap.Flat, EndCap = LineCap.Flat, LineJoin = LineJoin.Miter };
        Graphics.DrawLine(pen, x1, y1, x2, y2);
    }

    public void DrawDashedRectangle(TicketRect bounds, TicketColor color, float width, float dash, float gap)
    {
        using var pen = new Pen(ToColor(color), width) { DashPattern = [dash, gap] };
        Graphics.DrawRectangle(pen, bounds.Left, bounds.Top, bounds.Width, bounds.Height);
    }

    public void DrawCode(TicketRect bounds, TicketColor color)
    {
        if (_codeImage is null) return;
        // 条码接口给的是不透明白底，抠掉白色才不会在票面底纹上糊一条白带。
        using var attributes = new ImageAttributes();
        attributes.SetColorKey(Color.White, Color.White);
        var destination = Rectangle.Round(
            new RectangleF(bounds.Left, bounds.Top, bounds.Width, bounds.Height));
        Graphics.DrawImage(_codeImage, destination,
            0, 0, _codeImage.Width, _codeImage.Height, GraphicsUnit.Pixel, attributes);
    }

    public void DrawWatermark(string text, float centerX, float centerY, float angle, TicketFont spec,
        TicketColor color)
    {
        using var font = CreateFont(spec);
        using var brush = new SolidBrush(ToColor(color));
        using var format = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
        var state = Graphics.Save();
        Graphics.TranslateTransform(centerX, centerY);
        Graphics.RotateTransform(angle);
        Graphics.DrawString(text, font, brush, 0, 0, format);
        Graphics.Restore(state);
    }

    private Graphics Graphics => _graphics ?? throw new InvalidOperationException("渲染上下文尚未初始化");
    private static Color ToColor(TicketColor color) => Color.FromArgb(color.A, color.R, color.G, color.B);

    private void DrawWeightedString(string text, Font font, Brush brush, float x, float y,
        StringFormat format, bool bold)
    {
        Graphics.DrawString(text, font, brush, x, y, format);
        if (bold) Graphics.DrawString(text, font, brush, x + 1.1f, y, format);
    }

    private Font CreateFont(TicketFont spec)
    {
        var style = spec.Bold ? FontStyle.Bold : FontStyle.Regular;
        var family = spec.Family switch
        {
            TicketFontFamily.Song => SongFamily,
            TicketFontFamily.NewWei => NewWeiFamily,
            TicketFontFamily.YouYuan => YouYuanFamily,
            TicketFontFamily.LiSu => LiSuFamily,
            TicketFontFamily.TrainCode => _trainCodeFont.Value?.Family,
            TicketFontFamily.IdCode => _idCodeFont.Value?.Family,
            TicketFontFamily.Shanggu => ShangguFamily,
            TicketFontFamily.Gothic => GothicFamily,
            TicketFontFamily.KingHwa => KingHwaFamily,
            _ => null
        };
        var name = spec.Family switch
        {
            TicketFontFamily.Hei => "SimHei",
            TicketFontFamily.Times => "Times New Roman",
            TicketFontFamily.Arial => "Arial",
            _ => "SimSun"
        };
        try
        {
            if (family is not null)
            {
                var available = family.IsStyleAvailable(style) ? style : FontStyle.Regular;
                return new Font(family, spec.Size * _textScale, available, GraphicsUnit.Pixel);
            }
            return new Font(name, spec.Size * _textScale, style, GraphicsUnit.Pixel);
        }
        catch
        {
            return new Font(FontFamily.GenericSansSerif, spec.Size * _textScale, style,
                GraphicsUnit.Pixel);
        }
    }

    // GDI+ 的 DrawString 各家字体落点不一样，混排只能按真实墨迹对齐；
    // 每个「文字 + 字体」只实测一次。
    private TicketTextInk InkOf(Font font, string text, float measuredWidth)
    {
        var key = (text, font.FontFamily.Name, font.Style, font.Size);
        if (_inks.TryGetValue(key, out var cached)) return cached;
        const int margin = 8;
        var width = Math.Max(16, (int)Math.Ceiling(measuredWidth) + margin * 2);
        var height = Math.Max(8, (int)Math.Ceiling(font.Size * 3));
        using var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (var graphics = Graphics.FromImage(bitmap))
        {
            graphics.Clear(Color.White);
            graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            using var format = new StringFormat(StringFormat.GenericTypographic);
            graphics.DrawString(text, font, Brushes.Black, margin, 0, format);
        }

        var ink = InkOf(bitmap);
        var result = new TicketTextInk(ink.Top, ink.Bottom, ink.Left - margin, ink.Right - margin);
        _inks[key] = result;
        return result;
    }

    private static TicketTextInk InkOf(Bitmap bitmap)
    {
        var top = -1;
        var bottom = -1;
        var left = int.MaxValue;
        var right = -1;
        var data = bitmap.LockBits(new Rectangle(0, 0, bitmap.Width, bitmap.Height),
            ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            var bytes = new byte[data.Stride * data.Height];
            Marshal.Copy(data.Scan0, bytes, 0, bytes.Length);
            for (var y = 0; y < data.Height; y++)
            {
                var rowLeft = -1;
                var rowRight = -1;
                for (var x = 0; x < data.Width; x++)
                {
                    if (bytes[y * data.Stride + x * 4 + 2] >= 128) continue;
                    if (rowLeft < 0) rowLeft = x;
                    rowRight = x;
                }

                if (rowLeft < 0) continue;
                if (top < 0) top = y;
                bottom = y;
                left = Math.Min(left, rowLeft);
                right = Math.Max(right, rowRight);
            }
        }
        finally
        {
            bitmap.UnlockBits(data);
        }

        return top < 0
            ? new TicketTextInk(0, 0, 0, 0)
            : new TicketTextInk(top, bottom, left, right);
    }

    private FontFamily SongFamily => _songFont.Value?.Family
        ?? throw new TicketAssetException("无法读取宋体");

    private FontFamily NewWeiFamily => _newWeiFont.Value?.Family
        ?? throw new TicketAssetException("无法读取华文新魏");

    private FontFamily LiSuFamily => _liSuFont.Value?.Family
        ?? throw new TicketAssetException("无法读取隶书");

    private FontFamily YouYuanFamily => _youYuanFont.Value?.Family
        ?? throw new TicketAssetException("无法读取幼圆");

    private FontFamily ShangguFamily => _shangguFont.Value?.Family
        ?? throw new TicketAssetException("无法读取尚古黑体");

    private FontFamily GothicFamily => _gothicFont.Value?.Family
        ?? throw new TicketAssetException("无法读取ゴシックMB101");

    private FontFamily KingHwaFamily => _kingHwaFont.Value?.Family
        ?? throw new TicketAssetException("无法读取京华老宋体");

    private static PrivateFontResource? LoadPrivateFont(string path)
    {
        PrivateFontCollection? collection = null;
        try
        {
            collection = new PrivateFontCollection();
            collection.AddFontFile(path);
            // 失败分支必须释放集合：它持有 GDI+ 字体句柄，而渲染器是每请求新建的，
            // 不释放的话每次失败的车票生成都会漏掉一个句柄。
            if (collection.Families.Length == 0)
            {
                collection.Dispose();
                return null;
            }
            return new(collection, collection.Families[0]);
        }
        catch
        {
            collection?.Dispose();
            return null;
        }
    }

    private sealed record PrivateFontResource(PrivateFontCollection Collection, FontFamily Family);

    public void Dispose()
    {
        _background?.Dispose();
        _codeImage?.Dispose();
        if (_songFont.IsValueCreated) _songFont.Value?.Collection.Dispose();
        if (_newWeiFont.IsValueCreated) _newWeiFont.Value?.Collection.Dispose();
        if (_youYuanFont.IsValueCreated) _youYuanFont.Value?.Collection.Dispose();
        if (_liSuFont.IsValueCreated) _liSuFont.Value?.Collection.Dispose();
        if (_trainCodeFont.IsValueCreated) _trainCodeFont.Value?.Collection.Dispose();
        if (_idCodeFont.IsValueCreated) _idCodeFont.Value?.Collection.Dispose();
        if (_shangguFont.IsValueCreated) _shangguFont.Value?.Collection.Dispose();
        if (_gothicFont.IsValueCreated) _gothicFont.Value?.Collection.Dispose();
        if (_kingHwaFont.IsValueCreated) _kingHwaFont.Value?.Collection.Dispose();
    }
}
