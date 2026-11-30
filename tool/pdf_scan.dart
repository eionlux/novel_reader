import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final f = File(args.first);
  final bytes = f.readAsBytesSync();
  final s = latin1.decode(bytes, allowInvalid: true);
  print('size=${bytes.length}');
  print('head=${s.substring(0, 40).replaceAll('\n', '|')}');
  for (final key in [
    '/Type /Page',
    '/Type/Page',
    '/Type /Pages',
    '/Type /Catalog',
    '/Type/Catalog',
    '/ObjStm',
    '/XRef',
    '/Encrypt',
    'startxref',
    '/Filter /DCTDecode',
    '/Subtype /Image',
  ]) {
    final n = RegExp(key.replaceAll('/', r'\/')).allMatches(s).length;
    print('$key = $n');
  }
  final sx = s.lastIndexOf('startxref');
  print('startxref at ${sx} of ${s.length}: ${s.substring(sx, (sx + 80).clamp(0, s.length)).replaceAll('\n', '|')}');
}
