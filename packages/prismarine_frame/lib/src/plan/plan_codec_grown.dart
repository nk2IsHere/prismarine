part of 'plan_codec.dart';

/// Grown blocks as the writer sends them.
extension _WriterGrown on PlanWriter {
  /// Writes [b] as the block that it grew from and the bytes added since,
  /// when the builder marked it grown from a block that the reader holds.
  /// Returns false otherwise, and nothing is written.
  bool _grownBytes(Uint8List b) {
    final from = _grown[b];
    if (from == null || from.length > b.length) return false;
    final id = _ids[from];
    if (id == null) return false;
    _int(tagGrown);
    _int(id);
    _int(_bytes.length);
    // alloc: the added bytes of a grown block, copied as a block sent anew
    _bytes.add(b.sublist(from.length));
    _keepBlock(b, 0, b.length + PlanWriter._unhashed);
    return true;
  }
}
