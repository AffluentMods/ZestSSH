/// A list's sort as this device keeps it: what it goes by, and whether it runs
/// the other way. Kept as "name" or "name desc"; what cannot be read is no sort,
/// and the list opens in its usual order.
class SavedSort {
  const SavedSort(this.by, {this.reversed = false});

  final String by;
  final bool reversed;

  static SavedSort? parse(String? text) {
    final parts = text?.split(' ') ?? const [];
    if (parts.isEmpty || parts.length > 2 || parts.first.isEmpty) return null;
    if (parts.length == 2 && parts.last != 'desc') return null;
    return SavedSort(parts.first, reversed: parts.length == 2);
  }

  String get text => reversed ? '$by desc' : by;
}
