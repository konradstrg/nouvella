// Safe string and timestamp formatting utilities shared across screens and adapters.

/// Returns up to [maxLength] leading characters of [id], appending an ellipsis
/// if truncated. Never throws [RangeError] on short identifiers.
String shortId(String id, {int maxLength = 8, bool ellipsis = true}) {
  if (id.length <= maxLength) return id;
  final prefix = id.substring(0, maxLength);
  return ellipsis ? '$prefix…' : prefix;
}

/// Formats a UTC or local [DateTime] into a compact local timestamp
/// (`YYYY-MM-DD HH:MM`) without unsafe substring slicing.
String formatCompactLocalDateTime(DateTime dateTime) {
  final local = dateTime.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm';
}
