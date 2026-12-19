/// 全应用统一的日期/时间文本格式，避免各页面各写一份补零逻辑。
String formatDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

String formatClock(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:'
    '${value.minute.toString().padLeft(2, '0')}';

String formatDateTimeMinutes(DateTime value) =>
    '${formatDate(value)} ${formatClock(value)}';

String formatDateTimeSeconds(DateTime value) =>
    '${formatDateTimeMinutes(value)}:'
    '${value.second.toString().padLeft(2, '0')}';

String formatMonthDayTime(DateTime value) =>
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')} '
    '${formatClock(value)}';

String formatLocalDateTimeMinutes(DateTime value) =>
    formatDateTimeMinutes(value.toLocal());
