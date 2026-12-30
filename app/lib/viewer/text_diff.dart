/// Qué cambió entre dos versiones de un texto que se edita por el final:
/// cuántos caracteres borrar y qué escribir después.
({int erase, String insert}) textDiff(String before, String after) {
  final a = before.runes.toList(), b = after.runes.toList();
  var same = 0;
  while (same < a.length && same < b.length && a[same] == b[same]) {
    same++;
  }
  return (erase: a.length - same, insert: String.fromCharCodes(b.skip(same)));
}
