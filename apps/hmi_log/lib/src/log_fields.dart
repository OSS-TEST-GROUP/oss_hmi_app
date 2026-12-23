/// 로그 본문을 `<분류>: <무슨 일> 키=값 키="띄어 쓴 값"` 형식으로 만든다.
///
/// 앱마다 문장 모양이 달라 로그를 grep·비교하기 어려웠다. 분류(config/link/request/
/// response/...)를 앞에 두고 값은 키=값으로 붙여, 어느 앱 로그든 같은 방식으로 읽힌다.
///
/// - 값이 null 인 키는 뺀다.
/// - 값에 공백·따옴표·`=` 가 있거나 비어 있으면 큰따옴표로 감싼다(안의 `"` 는 `\"`).
/// - 줄바꿈은 `\n` 로 바꿔 한 줄을 유지한다.
/// - 값이 [maxValueLength] 자를 넘으면 자르고 `…(+N)` 을 붙인다 — 원본 메시지를 통째로
///   찍어 로그 창이 한 항목에 묻히는 것을 막는다.
String logLine(
  String category,
  String what, [
  Map<String, Object?> fields = const {},
]) {
  final buf = StringBuffer('$category: $what');
  fields.forEach((key, value) {
    if (value == null) return;
    buf.write(' $key=${_formatValue(value.toString())}');
  });
  return buf.toString();
}

/// 한 값이 넘지 않을 최대 글자 수.
const int maxValueLength = 200;

String _formatValue(String raw) {
  var v = raw.replaceAll('\r', '').replaceAll('\n', r'\n');
  if (v.length > maxValueLength) {
    v = '${v.substring(0, maxValueLength)}…(+${v.length - maxValueLength})';
  }
  final needsQuote = v.isEmpty || v.contains(RegExp(r'[\s"=]'));
  if (!needsQuote) return v;
  return '"${v.replaceAll('"', r'\"')}"';
}
